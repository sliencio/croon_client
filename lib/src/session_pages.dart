part of '../main.dart';

class LoginPage extends StatefulWidget {
  const LoginPage({super.key, this.apiFactory});
  final CroonApi Function(Uri)? apiFactory;

  @override
  State<LoginPage> createState() => _LoginPageState();
}

enum _AccountMode { online, offline, edit, remove }

typedef _AccountAction = ({SavedSession? profile, _AccountMode mode});

class _LoginPageState extends State<LoginPage> {
  final _vault = SessionVault();
  final _wan = TextEditingController(), _lan = TextEditingController();
  final _handle = TextEditingController(), _secret = TextEditingController();
  String _wanScheme = 'https', _lanScheme = 'http';
  bool _busy = false, _restoring = true, _switching = false;
  String? _error;
  bool _vaultLoaded = false;
  int _activation = 0;
  SavedSession? _editing;
  ClientState? _session;

  @override
  void initState() {
    super.initState();
    unawaited(_restore());
  }

  void _fill(SavedSession? profile) {
    _editing = profile;
    final wan = profile?.wan;
    final lan = profile?.lan;
    _wan.text = _host(wan);
    _lan.text = _host(lan);
    _wanScheme = wan?.scheme ?? 'https';
    _lanScheme = lan?.scheme ?? 'http';
    _handle.text = profile?.handle ?? '';
    _secret.clear();
    if (profile != null) unawaited(_fillPassword(profile));
  }

  Future<void> _fillPassword(SavedSession profile) async {
    final saved = await _vault.readPassword(profile.id);
    if (saved != null &&
        mounted &&
        _secret.text.isEmpty &&
        _handle.text == profile.handle) {
      _secret.text = saved;
    }
  }

  String _host(Uri? uri) =>
      uri == null ? '' : uri.toString().substring(uri.scheme.length + 3);

  Future<void> _restore() async {
    try {
      await _vault.load();
    } catch (_) {
      // Sign-in is still available when device storage cannot be read.
    }
    if (!mounted) return;
    _vaultLoaded = true;
    final profile = _vault.selected;
    if (profile != null) {
      _fill(profile);
      await _activate(profile);
      return;
    }
    // Signed out: still offer the most recent account's address and name.
    final recent = _vault.accounts.lastOrNull;
    if (recent != null) {
      _fill(recent);
      _editing = null;
      if (mounted) setState(() => _restoring = false);
      return;
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      if (!mounted) return;
      final last = prefs.getString('croon.lastAddress');
      if (last != null) {
        final uri = CroonApi.parseAddress(last);
        _wan.text = _host(uri);
        _wanScheme = uri.scheme;
      }
      _handle.text = prefs.getString('croon.lastHandle') ?? '';
    } catch (_) {}
    if (mounted) setState(() => _restoring = false);
  }

  void _enter(
    CroonApi api,
    SavedSession profile, {
    bool offline = false,
    bool stayOffline = false,
  }) {
    var routeVerified = !offline;
    final state = ClientState(
      api,
      offline: offline,
      stayOffline: stayOffline,
      routeVerified: routeVerified,
      alternateConnection: !offline && profile.addresses.length < 2
          ? null
          : () async {
              final alternate = await profile.connect(
                widget.apiFactory,
                exclude: routeVerified ? api.baseUri : null,
              );
              if (!mounted || _session?.api != api) {
                alternate.close();
                throw StateError('Session changed');
              }
              api.useConnection(alternate);
              routeVerified = true;
              alternate.close();
            },
    );
    setState(() {
      _session = state;
      _restoring = false;
      _busy = false;
      _error = null;
    });
    if (!offline) {
      unawaited(state.refresh());
      unawaited(state.syncPendingProgress());
    }
  }

  Future<void> _activate(SavedSession profile, {bool offline = false}) async {
    final activation = ++_activation;
    setState(() {
      _busy = true;
      _error = null;
      _fill(profile);
    });
    CroonApi? api;
    var unavailable = offline;
    try {
      if (!offline) api = await profile.connect(widget.apiFactory);
    } on ApiException catch (error) {
      if (!mounted || activation != _activation) return;
      if (error.status == 401 || error.status == 403) {
        // The session ended; sign in again with the saved password if any.
        api = await _relogin(profile);
        if (!mounted || activation != _activation) {
          api?.close();
          return;
        }
        if (api == null) {
          await _leaveSession();
          if (mounted && activation == _activation) {
            setState(() {
              _restoring = false;
              _busy = false;
              _error = context.croonText("登录已过期，请重新登录。");
            });
          }
          return;
        }
      } else {
        unavailable = true;
      }
    } catch (_) {
      unavailable = true;
    }
    api ??= profile.api(profile.addresses.first, widget.apiFactory);
    if (!mounted || activation != _activation) {
      api.close();
      return;
    }
    await _leaveSession();
    if (!mounted || activation != _activation) {
      api.close();
      return;
    }
    final updated = _profile(api, profile.wan, profile.lan, previous: profile);
    _vault.select(updated);
    await _persist();
    if (!mounted || activation != _activation) {
      api.close();
      return;
    }
    _enter(api, updated, offline: unavailable, stayOffline: offline);
  }

  Future<CroonApi?> _relogin(SavedSession profile) async {
    final secret = await _vault.readPassword(profile.id);
    if (secret == null || secret.isEmpty) return null;
    CroonApi create(Uri uri) => widget.apiFactory?.call(uri) ?? CroonApi(uri);
    CroonApi? api;
    try {
      api = profile.addresses.length == 1
          ? create(profile.addresses.first)
          : await raceConnections(profile.addresses, create, (api) async {
              api.serverId = await api.identifyServer();
              if (profile.serverId != null &&
                  api.serverId != profile.serverId) {
                throw const FormatException('Server identity mismatch');
              }
            });
      if (profile.serverId != null) api.serverId ??= profile.serverId;
      await api.login(profile.handle, secret, remember: true);
      if (api.member?['id'] != profile.member['id']) {
        throw const FormatException('Account identity mismatch');
      }
      return api;
    } catch (_) {
      api?.close();
      return null;
    }
  }

  Future<void> _offlineLogin() async {
    if (!_vaultLoaded || (_busy && !_restoring)) return;
    final accounts = _vault.accounts;
    final profile = _editing ?? _vault.selected ?? accounts.singleOrNull;
    if (profile != null) {
      await _activate(profile, offline: true);
      return;
    }
    if (accounts.isNotEmpty) {
      final selected = await showDialog<SavedSession>(
        context: context,
        builder: (context) => SimpleDialog(
          title: Text(context.croonText("离线登录")),
          children: [
            for (final account in accounts)
              SimpleDialogOption(
                onPressed: () => Navigator.pop(context, account),
                child: Text(account.handle),
              ),
          ],
        ),
      );
      if (mounted && selected != null) await _activate(selected, offline: true);
      return;
    }
    // A fresh installation can enter the local library without server credentials.
    ++_activation;
    final api = CroonApi(Uri.parse('https://offline.invalid'))
      ..member = {'id': 0, 'handle': ''};
    setState(() {
      _session = ClientState(api, offline: true, stayOffline: true);
      _restoring = false;
      _busy = false;
      _error = null;
    });
  }

  Widget _offlineButton() => OutlinedButton.icon(
    onPressed: _vaultLoaded && (!_busy || _restoring) ? _offlineLogin : null,
    icon: const Icon(Icons.cloud_off_outlined),
    label: Text(context.croonText("离线登录")),
  );

  Future<void> _leaveSession() async {
    final session = _session;
    if (session == null) return;
    await session.stopPlayback();
    if (mounted) setState(() => _session = null);
  }

  Future<void> _persist() async {
    try {
      await _vault.save();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(context.croonText("无法保存此设备上的账号。"))),
        );
      }
    }
  }

  SavedSession _profile(
    CroonApi api,
    Uri? wan,
    Uri? lan, {
    SavedSession? previous,
  }) {
    final id = api.member!['id'];
    final previousProfile =
        previous ??
        _vault.accounts.where((item) {
          return item.member['id'] == id &&
              (api.serverId != null && api.serverId == item.serverId ||
                  (item.serverId == null || item.serverId == api.serverId) &&
                      item.handle == api.member!['handle'] &&
                      item.addresses.contains(api.baseUri));
        }).firstOrNull;
    final cacheAddress = previousProfile?.cacheAddress ?? api.baseUri;
    final cacheServerId = previousProfile == null
        ? api.serverId
        : previousProfile.cacheServerId;
    api.cacheAddress = cacheAddress;
    api.cacheServerId = cacheServerId;
    return SavedSession(
      cacheAddress: cacheAddress,
      wan: wan,
      lan: lan,
      token: api.token!,
      rememberToken: api.rememberToken,
      member: api.member!,
      serverId: api.serverId,
      cacheServerId: cacheServerId,
    );
  }

  Uri? _parse(TextEditingController controller, String scheme) =>
      controller.text.trim().isEmpty
      ? null
      : CroonApi.parseAddress(
          controller.text,
          defaultScheme: scheme,
          translate: context.croonText,
        );

  Future<void> _login() async {
    if (_busy) return;
    CroonApi? api;
    try {
      final wan = _parse(_wan, _wanScheme);
      final lan = _parse(_lan, _lanScheme);
      final addresses = <Uri>{?lan, ?wan};
      if (addresses.isEmpty) {
        CroonApi.parseAddress('', translate: context.croonText);
      }
      final username = _handle.text.trim(), password = _secret.text;
      if (username.isEmpty || password.isEmpty) {
        throw FormatException(context.croonText("请输入账号和密码"));
      }
      setState(() {
        _busy = true;
        _error = null;
      });
      CroonApi create(Uri uri) => widget.apiFactory?.call(uri) ?? CroonApi(uri);
      // Probe both routes without credentials. Submit the password only to the
      // first responding Croon server, or directly when only one was entered.
      final pinned = _editing?.serverId;
      api = addresses.length == 1
          ? create(addresses.first)
          : await raceConnections(addresses, create, (api) async {
              api.serverId = await api.identifyServer();
              if (pinned != null && api.serverId != pinned) {
                throw FormatException(croonText("地址与已保存的服务器不匹配。"));
              }
            });
      final expectedServer = _editing?.serverId ?? api.serverId;
      if (_editing?.serverId != null &&
          api.serverId == null &&
          await api.identifyServer() != expectedServer) {
        throw FormatException(croonText("地址与已保存的服务器不匹配。"));
      }
      if (api.serverId != null && api.serverId != expectedServer) {
        throw FormatException(croonText("地址与已保存的服务器不匹配。"));
      }
      await api.login(username, password, remember: true);
      if (!mounted) {
        api.close();
        return;
      }
      if (expectedServer != null && expectedServer != api.serverId) {
        throw FormatException(context.croonText("地址与已保存的服务器不匹配。"));
      }
      TextInput.finishAutofillContext();
      final profile = _profile(api, wan, lan);
      _vault.select(profile);
      await _persist();
      try {
        await _vault.savePassword(profile.id, password);
      } catch (_) {
        // The session itself is saved; the password just won't be prefilled.
      }
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString('croon.lastAddress', (wan ?? lan).toString());
        await prefs.setString('croon.lastHandle', username);
      } catch (_) {}
      if (!mounted) {
        api.close();
        return;
      }
      _enter(api, profile);
    } catch (error) {
      api?.close();
      if (mounted) {
        setState(() {
          _busy = false;
          _error = context.croonText("连接失败：{0}", [error]);
        });
      }
    }
  }

  Future<void> _chooseAccount() async {
    if (_busy || _switching) return;
    _switching = true;
    try {
      final result = await Navigator.of(context).push<_AccountAction>(
        MaterialPageRoute(
          builder: (_) => _AccountPage(
            vault: _vault,
            inSession: _session != null,
            offline: _session?.offline ?? false,
          ),
        ),
      );
      if (!mounted || result == null) return;
      final profile = result.profile;
      if (profile == null || result.mode == _AccountMode.edit) {
        await _leaveSession();
        if (mounted) {
          setState(() {
            _error = null;
            _fill(profile);
          });
        }
      } else if (result.mode == _AccountMode.remove) {
        final session = _session!;
        await session.stopPlayback();
        try {
          if (!session.offline) await session.api.revokeSession();
        } catch (_) {}
        // Keep the account (address, name, password) so signing back in is
        // one tap; only its session is dropped.
        final index = _vault.accounts.indexWhere(
          (item) => item.id == profile.id,
        );
        final remaining = profile.signedOut();
        if (index >= 0) _vault.accounts[index] = remaining;
        _vault.active = null;
        await _persist();
        await _leaveSession();
        if (mounted) {
          setState(() {
            _error = null;
            _fill(remaining);
          });
        }
      } else {
        final offline = result.mode != _AccountMode.online;
        final current = _session;
        if (profile.id == _vault.active &&
            current != null &&
            !current.sessionExpired &&
            current.offline == offline &&
            current.stayOffline == offline) {
          return;
        }
        await _activate(profile, offline: offline);
      }
    } finally {
      _switching = false;
    }
  }

  Widget _addressField(
    TextEditingController controller,
    String scheme,
    String label,
    String hint,
    ValueChanged<String> onScheme,
  ) => TextField(
    controller: controller,
    enabled: !_busy,
    keyboardType: TextInputType.url,
    autocorrect: false,
    onChanged: (value) {
      final match = RegExp(
        r'^https?://',
        caseSensitive: false,
      ).firstMatch(value.trimLeft());
      if (match == null) return;
      final host = value.trimLeft().substring(match.end);
      controller.value = TextEditingValue(
        text: host,
        selection: TextSelection.collapsed(offset: host.length),
      );
      onScheme(match[0]!.toLowerCase().split(':').first);
    },
    decoration: InputDecoration(
      labelText: context.croonText(label),
      hintText: hint,
      prefixIcon: Padding(
        padding: const EdgeInsetsDirectional.only(start: 10, end: 8),
        child: DropdownButtonHideUnderline(
          child: DropdownButton<String>(
            value: scheme,
            items: const [
              DropdownMenuItem(value: 'http', child: Text('http://')),
              DropdownMenuItem(value: 'https', child: Text('https://')),
            ],
            onChanged: _busy ? null : (value) => onScheme(value!),
          ),
        ),
      ),
      border: const OutlineInputBorder(),
    ),
  );

  @override
  void dispose() {
    _wan.dispose();
    _lan.dispose();
    _handle.dispose();
    _secret.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final session = _session;
    if (session != null) {
      return ClientShell(
        key: ObjectKey(session),
        state: session,
        onSwitchAccount: _chooseAccount,
      );
    }
    if (_restoring) {
      return Scaffold(
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const CircularProgressIndicator(),
              const SizedBox(height: 20),
              _offlineButton(),
            ],
          ),
        ),
      );
    }
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 460),
            child: AutofillGroup(
              onDisposeAction: AutofillContextAction.cancel,
              child: ListView(
                shrinkWrap: true,
                padding: const EdgeInsets.all(28),
                children: [
                  Text(
                    context.croonText("连接你的声音"),
                    style: const TextStyle(
                      fontSize: 27,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(context.croonText("填写内网或外网地址，也可以同时填写。")),
                  const SizedBox(height: 24),
                  _addressField(
                    _wan,
                    _wanScheme,
                    "外网地址",
                    "example.com:4966",
                    (value) => setState(() => _wanScheme = value),
                  ),
                  const SizedBox(height: 14),
                  _addressField(
                    _lan,
                    _lanScheme,
                    "内网地址",
                    "192.168.1.10:4966",
                    (value) => setState(() => _lanScheme = value),
                  ),
                  const SizedBox(height: 14),
                  TextField(
                    controller: _handle,
                    enabled: !_busy,
                    autofillHints: const [AutofillHints.username],
                    autocorrect: false,
                    decoration: InputDecoration(
                      labelText: context.croonText("账号"),
                      border: const OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 14),
                  TextField(
                    controller: _secret,
                    enabled: !_busy,
                    autofillHints: const [AutofillHints.password],
                    obscureText: true,
                    onSubmitted: (_) => _login(),
                    decoration: InputDecoration(
                      labelText: context.croonText("密码"),
                      border: const OutlineInputBorder(),
                    ),
                  ),
                  if (_error case final error?)
                    Padding(
                      padding: const EdgeInsets.only(top: 14),
                      child: Text(
                        error,
                        style: TextStyle(color: context.colors.error),
                      ),
                    ),
                  const SizedBox(height: 20),
                  FilledButton(
                    onPressed: _busy ? null : _login,
                    child: Text(context.croonText(_busy ? "正在连接…" : "登录")),
                  ),
                  if (_vault.accounts.isNotEmpty)
                    TextButton(
                      onPressed: _busy ? null : _chooseAccount,
                      child: Text(context.croonText("切换账号")),
                    ),
                  const SizedBox(height: 8),
                  _offlineButton(),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _AccountPage extends StatelessWidget {
  const _AccountPage({
    required this.vault,
    required this.inSession,
    required this.offline,
  });
  final SessionVault vault;
  final bool inSession, offline;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(context.croonText("切换账号"))),
    body: ListView(
      padding: const EdgeInsets.all(16),
      children: [
        for (final profile in vault.accounts)
          ListTile(
            leading: Icon(
              inSession && profile.id == vault.active
                  ? Icons.check_circle_outline
                  : Icons.account_circle_outlined,
            ),
            title: Text('${profile.member['display_name'] ?? profile.handle}'),
            subtitle: Text(profile.addresses.join('\n')),
            onTap: () => Navigator.pop(context, (
              profile: profile,
              mode: _AccountMode.online,
            )),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  icon: const Icon(Icons.offline_pin_outlined),
                  tooltip: context.croonText("离线登录"),
                  onPressed: () => Navigator.pop(context, (
                    profile: profile,
                    mode: _AccountMode.offline,
                  )),
                ),
                IconButton(
                  icon: const Icon(Icons.edit_outlined),
                  tooltip: context.croonText("编辑"),
                  onPressed: () => Navigator.pop(context, (
                    profile: profile,
                    mode: _AccountMode.edit,
                  )),
                ),
              ],
            ),
          ),
        if (inSession && !offline && vault.selected != null)
          ListTile(
            leading: const Icon(Icons.cloud_off_outlined),
            title: Text(context.croonText("离线登录")),
            onTap: () => Navigator.pop(context, (
              profile: vault.selected,
              mode: _AccountMode.offline,
            )),
          ),
        ListTile(
          leading: const Icon(Icons.add),
          title: Text(context.croonText("添加服务器")),
          onTap: () =>
              Navigator.pop(context, (profile: null, mode: _AccountMode.edit)),
        ),
        if (inSession && vault.selected != null)
          ListTile(
            leading: const Icon(Icons.logout),
            title: Text(context.croonText("退出当前账号")),
            onTap: () async {
              final confirmed = await Navigator.of(context).push<bool>(
                MaterialPageRoute(builder: (_) => const _SignOutPage()),
              );
              if (confirmed == true && context.mounted) {
                Navigator.pop(context, (
                  profile: vault.selected,
                  mode: _AccountMode.remove,
                ));
              }
            },
          ),
      ],
    ),
  );
}

class _SignOutPage extends StatelessWidget {
  const _SignOutPage();

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(context.croonText("退出登录"))),
    body: Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460),
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                context.croonText("确定退出当前账号？"),
                style: Theme.of(context).textTheme.titleLarge,
              ),
              const SizedBox(height: 12),
              Text(context.croonText("退出后，此设备将停止自动登录。")),
              const SizedBox(height: 24),
              FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: context.colors.error,
                  foregroundColor: context.colors.onError,
                ),
                onPressed: () => Navigator.pop<bool>(context, true),
                child: Text(context.croonText("确认退出")),
              ),
              TextButton(
                onPressed: () => Navigator.pop<bool>(context, false),
                child: Text(context.croonText("取消")),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

part of '../main.dart';

class LoginPage extends StatefulWidget {
  const LoginPage({super.key, this.apiFactory});
  final CroonApi Function(Uri)? apiFactory;
  @override
  State<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends State<LoginPage> {
  final address = TextEditingController(),
      handle = TextEditingController(),
      secret = TextEditingController();
  String scheme = kIsWeb && Uri.base.scheme == 'https' ? 'https' : 'http';
  bool busy = false;
  bool _restoring = true;
  bool _settingAddress = false;
  String? error;
  ClientState? _session;

  @override
  void initState() {
    super.initState();
    address.addListener(_extractScheme);
    unawaited(_restore());
  }

  void _extractScheme() {
    if (_settingAddress) return;
    final match = RegExp(
      r'^https?://',
      caseSensitive: false,
    ).firstMatch(address.text.trimLeft());
    if (match == null) return;
    final pasted = match[0]!.toLowerCase();
    final host = address.text.trimLeft().substring(pasted.length);
    _settingAddress = true;
    address.value = TextEditingValue(
      text: host,
      selection: TextSelection.collapsed(offset: host.length),
    );
    _settingAddress = false;
    setState(() => scheme = pasted.substring(0, pasted.length - 3));
  }

  void _setAddress(Uri uri) {
    scheme = uri.scheme;
    address.text = uri.toString().substring(uri.scheme.length + 3);
  }

  Future<void> _restore() async {
    final api = await SavedSession.restore(apiFactory: widget.apiFactory);
    if (!mounted) {
      api?.close();
      return;
    }
    if (api == null) {
      try {
        final prefs = await SharedPreferences.getInstance();
        if (!mounted) return;
        final last = prefs.getString('croon.lastAddress');
        if (last != null) _setAddress(CroonApi.parseAddress(last));
        handle.text = prefs.getString('croon.lastHandle') ?? '';
      } catch (_) {}
      if (mounted) setState(() => _restoring = false);
      return;
    }
    _setAddress(api.baseUri);
    handle.text = '${api.member?['handle'] ?? ''}';
    try {
      await api.restoreSession();
      if (!mounted) {
        api.close();
        return;
      }
      _enter(api);
    } on ApiException catch (e) {
      if (!mounted) {
        api.close();
        return;
      }
      if (e.status == 401 || e.status == 403) {
        api.close();
        try {
          await SavedSession.forget();
        } catch (_) {}
        if (mounted) {
          setState(() {
            _restoring = false;
            error = context.croonText("登录已过期，请重新登录。");
          });
        }
      } else {
        _enter(api, offline: true);
      }
    } catch (_) {
      if (mounted) {
        _enter(api, offline: true);
      } else {
        api.close();
      }
    }
  }

  void _enter(CroonApi api, {bool offline = false}) {
    final state = ClientState(api, offline: offline);
    setState(() {
      _session = state;
      _restoring = false;
      busy = false;
    });
    if (!offline) {
      unawaited(state.refresh());
      unawaited(state.syncPendingProgress());
    }
  }

  @override
  void dispose() {
    address.dispose();
    handle.dispose();
    secret.dispose();
    super.dispose();
  }

  Future<void> login() async {
    if (busy) return;
    CroonApi? api;
    try {
      final uri = CroonApi.parseAddress(
        address.text,
        defaultScheme: scheme,
        translate: context.croonText,
      );
      final username = handle.text.trim();
      if (username.isEmpty || secret.text.isEmpty) {
        throw FormatException(context.croonText("请输入账号和密码"));
      }
      setState(() {
        busy = true;
        error = null;
      });
      api = widget.apiFactory?.call(uri) ?? CroonApi(uri);
      await api.login(username, secret.text, remember: true);
      if (!mounted) {
        api.close();
        return;
      }
      TextInput.finishAutofillContext();
      secret.clear();
      try {
        await SavedSession.save(api);
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString('croon.lastAddress', uri.toString());
        await prefs.setString('croon.lastHandle', username);
      } catch (_) {}
      if (!mounted) {
        api.close();
        return;
      }
      _enter(api);
    } catch (e) {
      api?.close();
      if (mounted) {
        setState(() {
          busy = false;
          error = context.croonText("连接失败：{0}", [e]);
        });
      }
    }
  }

  Widget _addressScheme() => Padding(
    padding: const EdgeInsetsDirectional.only(start: 10, end: 8),
    child: DropdownButtonHideUnderline(
      child: DropdownButton<String>(
        value: scheme,
        items: const [
          DropdownMenuItem(value: 'http', child: Text('http://')),
          DropdownMenuItem(value: 'https', child: Text('https://')),
        ],
        onChanged: busy
            ? null
            : (value) {
                if (value != null) setState(() => scheme = value);
              },
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final session = _session;
    if (session != null) {
      return ClientShell(
        key: ObjectKey(session),
        state: session,
        onSignedOut: () => setState(() => _session = null),
      );
    }
    if (_restoring) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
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
                    context.croonText("听"),
                    style: TextStyle(
                      color: context.colors.primary,
                      fontSize: 42,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    context.croonText("连接你的声音"),
                    style: TextStyle(fontSize: 27, fontWeight: FontWeight.w800),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    context.croonText("输入 Croon 服务端地址与账号"),
                    style: TextStyle(color: context.colors.onSurfaceVariant),
                  ),
                  const SizedBox(height: 28),
                  TextField(
                    controller: address,
                    keyboardType: TextInputType.url,
                    autocorrect: false,
                    decoration: InputDecoration(
                      labelText: context.croonText("服务器地址"),
                      hintText: 'example.com:4966',
                      prefixIcon: _addressScheme(),
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 14),
                  TextField(
                    controller: handle,
                    autofillHints: const [AutofillHints.username],
                    autocorrect: false,
                    decoration: InputDecoration(
                      labelText: context.croonText("账号"),
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 14),
                  TextField(
                    controller: secret,
                    autofillHints: const [AutofillHints.password],
                    obscureText: true,
                    onSubmitted: (_) {
                      if (!busy) login();
                    },
                    decoration: InputDecoration(
                      labelText: context.croonText("密码"),
                      border: OutlineInputBorder(),
                    ),
                  ),
                  if (error != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 14),
                      child: Text(
                        error!,
                        style: TextStyle(color: context.colors.error),
                      ),
                    ),
                  const SizedBox(height: 22),
                  FilledButton(
                    onPressed: busy ? null : login,
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Text(
                        busy
                            ? context.croonText("正在连接…")
                            : context.croonText("登录"),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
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
                onPressed: () => Navigator.pop(context, true),
                child: Text(context.croonText("确认退出")),
              ),
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: Text(context.croonText("取消")),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

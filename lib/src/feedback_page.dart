import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_windows/webview_flutter_windows.dart';

import 'localization.dart';

final croonFeedbackForm = parseFeedbackForm(
  const String.fromEnvironment(
    'CROON_TALLY_FORM_URL',
    defaultValue: 'https://tally.so/r/RW0VAd',
  ),
);

Uri? parseFeedbackForm(String value) {
  final uri = Uri.tryParse(value.trim());
  if (uri == null ||
      uri.scheme != 'https' ||
      uri.host != 'tally.so' ||
      uri.hasPort ||
      uri.userInfo.isNotEmpty ||
      !RegExp(r'^/r/[A-Za-z0-9]+/?$').hasMatch(uri.path)) {
    return null;
  }
  return Uri.https(uri.host, uri.path);
}

Uri feedbackLink(Uri form, {required String platform, String version = ''}) =>
    form.replace(
      queryParameters: {
        'platform': platform,
        if (version.isNotEmpty) 'app_version': version,
      },
    );

class FeedbackPage extends StatefulWidget {
  const FeedbackPage({super.key, required this.form});

  final Uri form;

  @override
  State<FeedbackPage> createState() => _FeedbackPageState();
}

class _FeedbackPageState extends State<FeedbackPage> {
  late final _link = _prepareLink();
  late final _webView = _createWebView();
  bool _loading = true;
  bool _failed = false;
  bool _showLink = false;

  Future<Uri> _prepareLink() async {
    final platform = kIsWeb ? 'web' : defaultTargetPlatform.name;
    var version = '';
    try {
      version = (await PackageInfo.fromPlatform()).version;
    } on Exception {
      // The feedback form still works on platforms without version support.
    }
    return feedbackLink(widget.form, platform: platform, version: version);
  }

  bool _canNavigate(String url) {
    final destination = Uri.tryParse(url);
    return destination?.scheme == 'https' &&
        destination?.host == widget.form.host &&
        destination?.hasPort == false &&
        destination?.userInfo.isEmpty == true;
  }

  void _pageLoaded() {
    if (mounted && _loading) setState(() => _loading = false);
  }

  void _pageFailed() {
    if (mounted && !_failed) setState(() => _failed = true);
  }

  Future<Widget?> _createWebView() async {
    if (kIsWeb) return null;
    final link = await _link;
    if (!mounted) return null;
    if (defaultTargetPlatform == TargetPlatform.windows) {
      return _WindowsFeedbackForm(
        link: link,
        onLoaded: _pageLoaded,
        onFailed: _pageFailed,
      );
    }
    if (WebViewPlatform.instance == null) return null;
    final controller = WebViewController();
    await controller.setJavaScriptMode(JavaScriptMode.unrestricted);
    await controller.setNavigationDelegate(
      NavigationDelegate(
        onNavigationRequest: (request) =>
            !request.isMainFrame || _canNavigate(request.url)
            ? NavigationDecision.navigate
            : NavigationDecision.prevent,
        onPageFinished: (_) => _pageLoaded(),
        onWebResourceError: (error) {
          if (error.isForMainFrame == true) _pageFailed();
        },
      ),
    );
    if (!mounted) return null;
    await controller.loadRequest(link);
    return WebViewWidget(controller: controller);
  }

  Future<void> _openBrowser(Uri link) async {
    try {
      if (await launchUrl(link, mode: LaunchMode.externalApplication)) return;
    } on Exception {
      // The link remains available to copy if a browser cannot be launched.
    }
    if (mounted) setState(() => _showLink = true);
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<Uri>(
    future: _link,
    builder: (context, link) => Scaffold(
      appBar: AppBar(
        title: Text(context.croonText("问题反馈")),
        actions: [
          if (link.data case final url?)
            IconButton(
              icon: const Icon(Icons.open_in_browser_outlined),
              tooltip: context.croonText("在浏览器中打开"),
              onPressed: () => _openBrowser(url),
            ),
        ],
      ),
      body: FutureBuilder<Widget?>(
        future: _webView,
        builder: (context, webView) {
          if (webView.connectionState != ConnectionState.done) {
            return const Center(child: CircularProgressIndicator());
          }
          if (webView.data case final form? when !_failed && !_showLink) {
            return Column(
              children: [
                if (_loading) const LinearProgressIndicator(),
                Expanded(child: form),
              ],
            );
          }
          return Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (link.data case final url?) ...[
                    FilledButton.icon(
                      icon: const Icon(Icons.open_in_new),
                      onPressed: () => _openBrowser(url),
                      label: Text(context.croonText("在浏览器中打开")),
                    ),
                    if (_showLink) ...[
                      const SizedBox(height: 12),
                      SelectableText(url.toString()),
                    ],
                  ],
                ],
              ),
            ),
          );
        },
      ),
    ),
  );
}

class _WindowsFeedbackForm extends StatefulWidget {
  const _WindowsFeedbackForm({
    required this.link,
    required this.onLoaded,
    required this.onFailed,
  });

  final Uri link;
  final VoidCallback onLoaded;
  final VoidCallback onFailed;

  @override
  State<_WindowsFeedbackForm> createState() => _WindowsFeedbackFormState();
}

class _WindowsFeedbackFormState extends State<_WindowsFeedbackForm> {
  final _controller = WebviewController();

  @override
  void initState() {
    super.initState();
    _controller.loadingState.listen((state) {
      if (mounted && state == LoadingState.navigationCompleted) {
        widget.onLoaded();
      }
    });
    _controller.onLoadError.listen((_) {
      if (mounted) widget.onFailed();
    });
    unawaited(_load());
  }

  Future<void> _load() async {
    try {
      await _controller.initialize();
      await _controller.setPopupWindowPolicy(WebviewPopupWindowPolicy.deny);
      await _controller.setDevToolsEnabled(false);
      if (!mounted) return;
      final embed = widget.link.replace(
        path: '/embed/${widget.link.pathSegments[1]}',
      );
      final src = const HtmlEscape(
        HtmlEscapeMode.attribute,
      ).convert(embed.toString());
      await _controller.loadStringContent('''
<!doctype html>
<html>
<head>
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; frame-src https://tally.so; style-src 'unsafe-inline'">
<meta name="viewport" content="width=device-width, initial-scale=1">
<style>html, body, iframe { width: 100%; height: 100%; margin: 0; border: 0; display: block; }</style>
</head>
<body><iframe src="$src" title="Tally" sandbox="allow-scripts allow-forms allow-same-origin"></iframe></body>
</html>
''');
      if (mounted) setState(() {});
    } on Exception {
      if (mounted) widget.onFailed();
    }
  }

  @override
  Widget build(BuildContext context) => _controller.value.isInitialized
      ? Webview(_controller)
      : const SizedBox.expand();

  @override
  void dispose() {
    unawaited(_controller.dispose());
    super.dispose();
  }
}

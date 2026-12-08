import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:webview_flutter/webview_flutter.dart';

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

  Future<WebViewController?> _createWebView() async {
    if (kIsWeb || WebViewPlatform.instance == null) return null;
    final link = await _link;
    if (!mounted) return null;
    final controller = WebViewController();
    await controller.setJavaScriptMode(JavaScriptMode.unrestricted);
    await controller.setNavigationDelegate(
      NavigationDelegate(
        onNavigationRequest: (request) {
          final destination = Uri.tryParse(request.url);
          return !request.isMainFrame ||
                  (destination?.scheme == 'https' &&
                      destination?.host == widget.form.host)
              ? NavigationDecision.navigate
              : NavigationDecision.prevent;
        },
        onPageFinished: (_) {
          if (mounted) setState(() => _loading = false);
        },
        onWebResourceError: (error) {
          if (mounted && error.isForMainFrame == true) {
            setState(() => _failed = true);
          }
        },
      ),
    );
    await controller.loadRequest(link);
    return controller;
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
      body: FutureBuilder<WebViewController?>(
        future: _webView,
        builder: (context, webView) {
          if (webView.connectionState != ConnectionState.done) {
            return const Center(child: CircularProgressIndicator());
          }
          if (webView.data case final controller? when !_failed && !_showLink) {
            return Column(
              children: [
                if (_loading) const LinearProgressIndicator(),
                Expanded(child: WebViewWidget(controller: controller)),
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

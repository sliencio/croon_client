part of '../main.dart';

class _EpubPage extends StatefulWidget {
  const _EpubPage({
    required this.api,
    required this.workId,
    required this.book,
  });

  final CroonApi api;
  final int workId;
  final Map<String, dynamic> book;

  @override
  State<_EpubPage> createState() => _EpubPageState();
}

class _EpubPageState extends State<_EpubPage> {
  int _page = 1, _total = 0;
  String _text = '';
  Object? _error;
  bool _loading = false;
  final _scroll = ScrollController();

  String get _base => '/works/${widget.workId}/ebooks/${widget.book['name']}';

  @override
  void initState() {
    super.initState();
    unawaited(_load(widget.book['page'] as int? ?? 1, save: false));
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _load(int page, {bool save = true}) async {
    if (_loading) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final chapter = await widget.api.get(
        '$_base/chapter',
        query: {'page': '$page'},
      );
      if (!mounted) return;
      final loaded = chapter['page'] as int;
      if (_scroll.hasClients) _scroll.jumpTo(0);
      setState(() {
        _page = loaded;
        _total = chapter['total'] as int;
        _text = chapter['text'] as String;
      });
      if (save) {
        await widget.api.request(
          'PUT',
          '$_base/progress',
          body: {'page': loaded},
        );
        widget.book['page'] = loaded;
      }
    } catch (error) {
      if (mounted) setState(() => _error = error);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(widget.book['name'] as String)),
    body: Column(
      children: [
        if (_loading) const LinearProgressIndicator(),
        if (_error != null)
          ListTile(
            title: Text('$_error'),
            trailing: TextButton(
              onPressed: _loading ? null : () => _load(_page),
              child: Text(context.croonText("重试")),
            ),
          ),
        Expanded(
          child: SingleChildScrollView(
            controller: _scroll,
            padding: const EdgeInsets.all(24),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 700),
                child: SelectableText(
                  _text,
                  style: const TextStyle(fontSize: 17, height: 1.7),
                ),
              ),
            ),
          ),
        ),
        if (_total > 0)
          SafeArea(
            top: false,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                TextButton(
                  onPressed: _loading || _page <= 1
                      ? null
                      : () => _load(_page - 1),
                  child: Text(context.croonText("上一章")),
                ),
                Text('$_page / $_total'),
                TextButton(
                  onPressed: _loading || _page >= _total
                      ? null
                      : () => _load(_page + 1),
                  child: Text(context.croonText("下一章")),
                ),
              ],
            ),
          ),
      ],
    ),
  );
}

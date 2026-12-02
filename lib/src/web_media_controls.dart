import 'dart:js_interop';

@JS('navigator.mediaSession')
external _MediaSession? get _mediaSession;

extension type _MediaSession(JSObject _) implements JSObject {
  external set metadata(_MediaMetadata? value);
}

@JS('MediaMetadata')
extension type _MediaMetadata._(JSObject _) implements JSObject {
  external factory _MediaMetadata(JSObject options);
}

void publishWebMedia(
  String? title,
  String? artist,
  String? album,
  Uri? artwork,
) {
  final session = _mediaSession;
  if (session == null) return;
  session.metadata = title == null
      ? null
      : _MediaMetadata(
          {
                'title': title,
                'artist': artist,
                'album': album,
                if (artwork != null)
                  'artwork': [
                    {'src': artwork.toString()},
                  ],
              }.jsify()
              as JSObject,
        );
}

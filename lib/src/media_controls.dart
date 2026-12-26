import 'dart:async';
import 'dart:ui' show Color;

import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart' as audio;

import 'chapter_label.dart';
import 'client_state.dart';
import 'harmonyos.dart';
import 'localization.dart';
import 'podcast_playback.dart';
import 'web_media_controls_stub.dart'
    if (dart.library.js_interop) 'web_media_controls.dart';

CroonMediaHandler? mediaHandler;
bool get handlesMobileInterruptions =>
    !kIsWeb &&
    !isHarmonyOS &&
    (defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.iOS);

Future<void> initializeMediaControls() async {
  if (kIsWeb) {
    mediaHandler = CroonMediaHandler();
    return;
  }
  if (!isHarmonyOS &&
      defaultTargetPlatform != TargetPlatform.android &&
      defaultTargetPlatform != TargetPlatform.iOS) {
    return;
  }
  try {
    mediaHandler = await AudioService.init(
      builder: CroonMediaHandler.new,
      config: AudioServiceConfig(
        androidNotificationChannelId: 'com.croon.croon_client.playback.v3',
        androidNotificationChannelName: '沐声 · ${croonText("播放")}',
        notificationColor: const Color(0xff26776b),
        androidNotificationIcon: 'drawable/ic_stat_playback',
        androidStopForegroundOnPause: false,
      ),
    );
    final session = await AudioSession.instance;
    await session.configure(
      const AudioSessionConfiguration.music().copyWith(
        androidWillPauseWhenDucked: true,
      ),
    );
    if (handlesMobileInterruptions) {
      session.interruptionEventStream.listen((event) {
        final client = mediaHandler?._client;
        if (client == null) return;
        unawaited(
          client
              .audioInterruption(
                begin: event.begin,
                resume: event.type != AudioInterruptionType.unknown,
              )
              .catchError((Object error) {
                debugPrint('Audio interruption: $error');
              }),
        );
      });
      session.becomingNoisyEventStream.listen((_) {
        final client = mediaHandler?._client;
        if (client != null) {
          unawaited(client.pausePlayback(waitForProgress: false));
        }
      });
    }
  } catch (_) {
    if (!isHarmonyOS) rethrow;
  }
}

class CroonMediaHandler extends BaseAudioHandler {
  ClientState? _client;
  int? _trackId;
  String? _publishedItem;

  bool get _android =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  // Android 的活动队列项与媒体元数据保持一致，避免向系统发送整个曲库。
  void _setItem(MediaItem? item) {
    _publishedItem = null;
    if (_android) queue.add(item == null ? const [] : [item]);
    mediaItem.add(item);
  }

  void attach(ClientState client) {
    _client?.removeListener(_publish);
    _client = client;
    client.addListener(_publish);
    _publish();
  }

  void detach(ClientState client) {
    if (!identical(_client, client)) return;
    client.removeListener(_publish);
    _client = null;
    _trackId = null;
    _setItem(null);
    publishWebMedia(null, null, null, null);
    playbackState.add(PlaybackState());
  }

  PodcastPlayback? get _podcast {
    final playback = _client?.currentPodcastPlayback;
    return playback?.episode == null ? null : playback;
  }

  void _publish() {
    final client = _client;
    if (kIsWeb && client?.currentPodcastPlayback?.episode != null) {
      if (mediaItem.value != null) {
        _setItem(null);
        publishWebMedia(null, null, null, null);
      }
      return;
    }
    if (_podcast case final podcast?) {
      final episode = podcast.episode!;
      _trackId = null;
      final id = 'podcast:${podcast.episodeId}';
      if (mediaItem.value?.id != id ||
          mediaItem.value?.duration != podcast.player.duration) {
        _setItem(
          MediaItem(
            id: id,
            title: episode['title'] as String? ?? '',
            artist: episode['feed_title'] as String?,
            duration: podcast.player.duration,
          ),
        );
      }
      _publishState(
        podcast.player,
        loading: podcast.loading,
        playing: podcast.player.playing,
        previous: false,
        next: podcast.hasNext,
      );
      return;
    }
    final track = client?.currentTrack;
    final work = client?.currentWork;
    if (client == null || track == null || work == null) {
      if (mediaItem.value != null) {
        _setItem(null);
        playbackState.add(PlaybackState());
      }
      return;
    }
    final player = client.player;
    final item = mediaItem.value;
    final cover = client.musicCoverId != null
        ? '/tracks/${client.musicCoverId}/cover'
        : work.cover
        ? '/works/${work.id}/cover'
        : null;
    final coverHash = client.musicCoverId != null
        ? client.musicCoverHash
        : work.coverHash;
    final artwork = cover == null
        ? null
        : client.api.uri(cover, {
            if (kIsWeb) 'token': client.api.token ?? '',
            if (coverHash.isNotEmpty) 'v': coverHash,
          });
    final duration =
        player.duration ??
        (track.durationMs > 0
            ? Duration(milliseconds: track.durationMs)
            : null);
    if (_trackId != track.id ||
        item?.duration != duration ||
        item?.artUri != artwork) {
      _trackId = track.id;
      final book = work.contentType == 'audiobook';
      final chapter = formatChapterLabel(trackNumber(track, client.trackIndex));
      final title = book || track.title.trim().isEmpty
          ? work.title
          : track.title;
      final metadata = MediaItem(
        id: '${track.id}',
        title: title,
        album: book ? chapter : work.title,
        displayTitle: title,
        displaySubtitle: book
            ? [chapter, work.author].where((s) => s.isNotEmpty).join(' · ')
            : work.author,
        displayDescription: work.title,
        artist: work.author,
        duration: duration,
        artUri: artwork,
        artHeaders: artwork == null || kIsWeb ? null : client.api.authorization,
      );
      _setItem(metadata);
      if (kIsWeb) {
        publishWebMedia(
          metadata.title,
          metadata.artist,
          metadata.album,
          artwork,
        );
      }
    }
    if (kIsWeb) return;
    final playing = client.switchingTrack
        ? client.intendsToPlay
        : player.playing;
    _publishState(
      player,
      loading: client.switchingTrack,
      playing: playing,
      waiting: client.waitingForPlayback,
    );
  }

  void _publishState(
    audio.AudioPlayer player, {
    required bool loading,
    required bool playing,
    bool waiting = false,
    bool previous = true,
    bool next = true,
  }) {
    final controls = [
      if (previous) MediaControl.skipToPrevious,
      playing || waiting ? MediaControl.pause : MediaControl.play,
      if (next) MediaControl.skipToNext,
      MediaControl.stop,
    ];
    final updated = PlaybackState(
      controls: controls,
      queueIndex: _android && mediaItem.value != null ? 0 : null,
      systemActions: {
        MediaAction.seek,
        if (_android) ...{
          MediaAction.play,
          MediaAction.pause,
          MediaAction.playPause,
        },
      },
      androidCompactActionIndices: List.generate(controls.length - 1, (i) => i),
      processingState: loading
          ? AudioProcessingState.buffering
          : switch (player.processingState) {
              audio.ProcessingState.idle => AudioProcessingState.idle,
              audio.ProcessingState.loading => AudioProcessingState.loading,
              audio.ProcessingState.buffering => AudioProcessingState.buffering,
              audio.ProcessingState.ready => AudioProcessingState.ready,
              audio.ProcessingState.completed => AudioProcessingState.completed,
            },
      playing: playing,
      updatePosition: player.position,
      bufferedPosition: player.bufferedPosition,
      speed: player.speed,
    );
    // 系统会根据上次位置、时间和倍速推算进度。缓存、列表等无关变化
    // 不需要把同一播放状态再次发到原生媒体会话。
    final last = playbackState.value;
    if (_publishedItem == mediaItem.value?.id &&
        last.playing == updated.playing &&
        last.processingState == updated.processingState &&
        last.speed == updated.speed &&
        last.bufferedPosition == updated.bufferedPosition &&
        listEquals(last.controls, controls) &&
        (last.position - updated.updatePosition).abs() <
            const Duration(milliseconds: 250)) {
      return;
    }
    _publishedItem = mediaItem.value?.id;
    playbackState.add(updated);
  }

  @override
  Future<void> play() async {
    if (_podcast case final podcast?) {
      if (!podcast.player.playing) await podcast.toggle();
      return;
    }
    final client = _client;
    if (client != null &&
        !playbackState.value.playing &&
        !client.waitingForPlayback) {
      unawaited(client.togglePlayback().catchError((Object _) {}));
    }
  }

  @override
  Future<void> pause() async {
    if (_podcast case final podcast?) {
      if (podcast.player.playing) await podcast.toggle();
      return;
    }
    final client = _client;
    if (client == null) return;
    await client.pausePlayback();
  }

  @override
  Future<void> seek(Duration position) async {
    if (_podcast case final podcast?) {
      await podcast.seek(position);
      return;
    }
    final client = _client;
    if (client == null) return;
    await client.seekTo(position);
    await client.saveProgress();
  }

  @override
  Future<void> skipToNext() async {
    if (_podcast case final podcast?) {
      await podcast.next();
      return;
    }
    final client = _client;
    if (client != null) await client.skipTrack(1);
  }

  @override
  Future<void> skipToPrevious() async {
    if (_podcast case final podcast?) {
      await podcast.seek(Duration.zero);
      return;
    }
    final client = _client;
    if (client != null) await client.skipTrack(-1);
  }

  @override
  Future<void> stop() async {
    if (_podcast case final podcast?) {
      await podcast.close();
      await super.stop();
      return;
    }
    final client = _client;
    if (client != null) {
      await client.stopPlayback();
    }
    await super.stop();
  }
}

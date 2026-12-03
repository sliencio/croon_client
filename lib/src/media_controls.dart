import 'dart:async';

import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart' as audio;

import 'chapter_label.dart';
import 'client_state.dart';
import 'harmonyos.dart';
import 'localization.dart';
import 'web_media_controls_stub.dart'
    if (dart.library.js_interop) 'web_media_controls.dart';

CroonMediaHandler? mediaHandler;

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
        androidNotificationChannelId: 'com.croon.croon_client.playback',
        androidNotificationChannelName: '沐声 · ${croonText("播放")}',
        androidStopForegroundOnPause: false,
      ),
    );
    final session = await AudioSession.instance;
    await session.configure(const AudioSessionConfiguration.music());
  } catch (_) {
    if (!isHarmonyOS) rethrow;
  }
}

class CroonMediaHandler extends BaseAudioHandler {
  ClientState? _client;
  int? _trackId;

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
    mediaItem.add(null);
    publishWebMedia(null, null, null, null);
    playbackState.add(PlaybackState());
  }

  void _publish() {
    final client = _client;
    if (kIsWeb && client?.currentPodcastPlayback?.episode != null) {
      if (mediaItem.value != null) {
        mediaItem.add(null);
        publishWebMedia(null, null, null, null);
      }
      return;
    }
    final track = client?.currentTrack;
    final work = client?.currentWork;
    if (client == null || track == null || work == null) return;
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
      final metadata = MediaItem(
        id: '${track.id}',
        title: book ? work.title : track.title,
        album: book
            ? formatChapterLabel(trackNumber(track, client.trackIndex))
            : work.title,
        artist: work.author,
        duration: duration,
        artUri: artwork,
        artHeaders: artwork == null || kIsWeb ? null : client.api.authorization,
      );
      mediaItem.add(metadata);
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
    playbackState.add(
      PlaybackState(
        controls: [
          MediaControl.skipToPrevious,
          playing || client.waitingForPlayback
              ? MediaControl.pause
              : MediaControl.play,
          MediaControl.skipToNext,
          MediaControl.stop,
        ],
        systemActions: const {MediaAction.seek},
        androidCompactActionIndices: const [0, 1, 2],
        processingState: client.switchingTrack
            ? AudioProcessingState.buffering
            : switch (player.processingState) {
                audio.ProcessingState.idle => AudioProcessingState.idle,
                audio.ProcessingState.loading => AudioProcessingState.loading,
                audio.ProcessingState.buffering =>
                  AudioProcessingState.buffering,
                audio.ProcessingState.ready => AudioProcessingState.ready,
                audio.ProcessingState.completed =>
                  AudioProcessingState.completed,
              },
        playing: playing,
        updatePosition: player.position,
        bufferedPosition: player.bufferedPosition,
        speed: player.speed,
        queueIndex: client.trackIndex,
      ),
    );
  }

  @override
  Future<void> play() async {
    final client = _client;
    if (client != null &&
        !playbackState.value.playing &&
        !client.waitingForPlayback) {
      unawaited(client.togglePlayback().catchError((Object _) {}));
    }
  }

  @override
  Future<void> pause() async {
    final client = _client;
    if (client == null) return;
    await client.pausePlayback();
  }

  @override
  Future<void> seek(Duration position) async {
    final client = _client;
    if (client == null) return;
    await client.seekTo(position);
    await client.saveProgress();
  }

  @override
  Future<void> skipToNext() async {
    final client = _client;
    if (client != null) await client.startTrack(client.trackIndex + 1);
  }

  @override
  Future<void> skipToPrevious() async {
    final client = _client;
    if (client != null) await client.startTrack(client.trackIndex - 1);
  }

  @override
  Future<void> stop() async {
    final client = _client;
    if (client != null) {
      await client.stopPlayback();
    }
    await super.stop();
  }
}

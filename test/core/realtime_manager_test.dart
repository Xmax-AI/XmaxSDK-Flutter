import 'dart:async';
import 'package:xmax_sdk/src/service/realtime/RealtimeMediaFrame.dart';
import 'package:xmax_sdk/src/media/external/RealtimeExternalVideoSource.dart';
import 'package:xmax_sdk/src/stream/quality/QualityConfiguration.dart';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:xmax_sdk/src/core/realtime/RealtimeConfiguration.dart';
import 'package:xmax_sdk/src/core/realtime/XmaxRealtimeErrorManager.dart';
import 'package:xmax_sdk/src/service/realtime/RealtimeModel.dart';
import 'package:xmax_sdk/src/stream/quality/RealtimeQualityLevel.dart';
import 'package:xmax_sdk/src/core/realtime/XmaxRealtimeConnectionManager.dart';
import 'package:xmax_sdk/src/core/realtime/XmaxRealtimeGenerationManager.dart';
import 'package:xmax_sdk/src/core/realtime/XmaxRealtimeManager.dart';
import 'package:xmax_sdk/src/core/realtime/XmaxRealtimeManaging.dart';
import 'package:xmax_sdk/src/core/XmaxClient.dart';
import 'package:xmax_sdk/src/core/XmaxConfiguration.dart';
import 'package:xmax_sdk/src/foundation/errors/XmaxError.dart';
import 'package:xmax_sdk/src/foundation/media/camera/CameraPosition.dart';
import 'package:xmax_sdk/src/foundation/rtc/RemoteStream.dart';
import 'package:xmax_sdk/src/foundation/rtc/VideoStatistics.dart';
import 'package:xmax_sdk/src/media/interaction/InteractionFrame.dart';
import 'package:xmax_sdk/src/media/MediaControlling.dart';
import 'package:xmax_sdk/src/render/RenderControlling.dart';
import 'package:xmax_sdk/src/service/realtime/RealtimeCameraRatio.dart';
import 'package:xmax_sdk/src/service/realtime/RealtimeContext.dart';
import 'package:xmax_sdk/src/service/realtime/RealtimeMediaStream.dart';
import 'package:xmax_sdk/src/service/realtime/RealtimeNetworkQuality.dart';
import 'package:xmax_sdk/src/service/realtime/RealtimePoint.dart';
import 'package:xmax_sdk/src/service/realtime/RealtimeSession.dart';
import 'package:xmax_sdk/src/service/realtime/RealtimeSessionConnection.dart';
import 'package:xmax_sdk/src/service/realtime/RealtimeSessionServicing.dart';
import 'package:xmax_sdk/src/service/realtime/RealtimeState.dart';
import 'package:xmax_sdk/src/service/realtime/RealtimeVideoFormat.dart';
import 'package:xmax_sdk/src/service/realtime/RealtimeVideoTrack.dart';
import 'package:xmax_sdk/src/stream/StreamControlling.dart';

void main() {
  test(
    'HTTP heartbeats start after generating commits and measure startup only once per session',
    () async {
      var now = 1000000;
      final deps = _Dependencies(now: () => now);
      final manager = deps.manager;
      deps.sessions.onCreateSession = () => now = 2200000;
      final local = await manager.createLocalCameraStream();
      await manager.connect(localStream: local);
      deps.connection.startHeartbeat(sessionID: 'obsolete-session');
      expect(deps.sessions.heartbeatStarts, isEmpty);

      deps.render.readyGate = Completer<void>();
      final starting = manager.startGeneration(
        context: RealtimeContext(prompt: 'first'),
      );
      await deps.render.waiting.future;
      expect(deps.sessions.heartbeatStarts, isEmpty);
      now = 4000001;
      var generatingNotifications = 0;
      await manager.setStateListener((state) {
        if (state.connectionState == RealtimeConnectionState.generating) {
          generatingNotifications++;
          expect(deps.sessions.heartbeatStarts, hasLength(1));
          expect(deps.sessions.heartbeatStarts.single, (
            sessionID: 'session-1',
            graceSeconds: 4,
          ));
        }
      });
      deps.render.readyGate!.complete();
      await starting;
      expect(generatingNotifications, 1);

      await manager.setStateListener(null);
      deps.connection.startHeartbeat(sessionID: 'session-1');
      await manager.startGeneration(
        context: RealtimeContext(prompt: 'updated'),
      );
      await manager.stopGeneration();
      expect(
        (await manager.currentState).connectionState,
        RealtimeConnectionState.connected,
      );
      await manager.startGeneration();
      expect(deps.sessions.heartbeatStarts, hasLength(1));

      await manager.disconnect();
      deps.connection.startHeartbeat(sessionID: 'session-1');
      expect(deps.sessions.heartbeatStarts, hasLength(1));
      deps.sessions.onCreateSession = null;
      now = 10000000;
      await manager.connect(localStream: local);
      expect(deps.sessions.heartbeatStarts, hasLength(1));
      now = 11000000;
      await manager.startGeneration(
        context: RealtimeContext(prompt: 'new session'),
      );
      expect(deps.sessions.heartbeatStarts, [
        (sessionID: 'session-1', graceSeconds: 4),
        (sessionID: 'session-1', graceSeconds: 1),
      ]);
      await manager.close();
    },
  );

  for (final (elapsed, seconds) in [
    (-1, 0),
    (0, 0),
    (1, 1),
    (999999, 1),
    (1000000, 1),
    (1000001, 2),
  ]) {
    test(
      'first heartbeat rounds $elapsed microseconds up to $seconds nonnegative seconds',
      () async {
        var now = 10000000;
        final deps = _Dependencies(now: () => now);
        final local = await deps.manager.createLocalCameraStream();
        await deps.manager.connect(localStream: local);
        now += elapsed;
        await deps.manager.startGeneration(
          context: RealtimeContext(prompt: 'test'),
        );
        expect(deps.sessions.heartbeatStarts.single.graceSeconds, seconds);
        await deps.manager.close();
      },
    );
  }

  test('failed generation never starts a session heartbeat', () async {
    final deps = _Dependencies();
    final local = await deps.manager.createLocalCameraStream();
    await deps.manager.connect(localStream: local);
    deps.render.readyError = StateError('first frame failed');
    await expectLater(
      deps.manager.startGeneration(context: RealtimeContext(prompt: 'test')),
      throwsA(isA<XmaxError>()),
    );
    deps.connection.startHeartbeat(sessionID: 'session-1');
    expect(deps.sessions.heartbeatStarts, isEmpty);
    await deps.manager.close();
  });

  test(
    'disconnect before the first result never starts a session heartbeat',
    () async {
      final deps = _Dependencies();
      final local = await deps.manager.createLocalCameraStream();
      await deps.manager.connect(localStream: local);
      deps.render.readyGate = Completer<void>();
      final starting = expectLater(
        deps.manager.startGeneration(context: RealtimeContext(prompt: 'test')),
        throwsA(
          isA<XmaxError>().having(
            (error) => error.code,
            'code',
            XmaxErrorCode.cancelled,
          ),
        ),
      );
      await deps.render.waiting.future;
      await deps.manager.disconnect();
      await starting;
      expect(deps.sessions.heartbeatStarts, isEmpty);
      expect(
        (await deps.manager.currentState).connectionState,
        RealtimeConnectionState.ready,
      );
      await deps.manager.close();
    },
  );

  test(
    'condition update errors do not interrupt microphone capture on an active connection',
    () async {
      final deps = _Dependencies();
      final local = await deps.manager.createLocalCameraStream(
        useMicrophone: true,
      );
      await deps.manager.startGeneration(
        localStream: local,
        context: RealtimeContext(prompt: 'first'),
      );
      deps.stream.updateError = StateError('condition failed');
      await expectLater(
        deps.manager.startGeneration(
          context: RealtimeContext(prompt: 'second'),
        ),
        throwsA(isA<XmaxError>()),
      );
      expect(deps.media.microphoneStarts, 1);
      expect(deps.media.microphoneStops, 0);
      expect(deps.media.microphoneActive, isTrue);
      expect(deps.stream.disconnectCount, 0);
      await deps.manager.close();
      expect(deps.media.microphoneStops, 1);
    },
  );

  test(
    'microphone opt-in survives disconnect and reconnect without stopping preview',
    () async {
      final deps = _Dependencies();
      final local = await deps.manager.createLocalCameraStream(
        useMicrophone: true,
      );
      expect(deps.media.useMicrophone, isTrue);
      expect(deps.media.microphoneStarts, 0);
      deps.media.notifyPreviewReady();
      await deps.manager.connect(localStream: local);
      expect(deps.media.microphoneActive, isTrue);
      await deps.manager.disconnect();
      expect(deps.media.microphoneStops, 1);
      expect(deps.media.microphoneActive, isFalse);
      expect(deps.media.currentTrack, same(local.videoTrack));
      expect(deps.media.stopCount, 0);
      expect(
        (await deps.manager.currentState).connectionState,
        RealtimeConnectionState.ready,
      );
      await deps.manager.connect(localStream: local);
      expect(deps.media.microphoneStarts, 2);
      await deps.manager.close();
      expect(deps.media.microphoneStops, 2);
      expect(deps.media.stopCount, 1);
    },
  );

  test('default camera connections never start microphone capture', () async {
    final deps = _Dependencies();
    final local = await deps.manager.createLocalCameraStream();
    expect(deps.media.useMicrophone, isFalse);
    await deps.manager.connect(localStream: local);
    await deps.manager.disconnect();
    await deps.manager.close();
    expect(deps.media.microphoneStarts, 0);
    expect(deps.media.microphoneStops, 0);
  });

  for (final failure in ['microphone', 'connection', 'generation']) {
    test(
      '$failure startup failure stops microphone and retains camera preview',
      () async {
        final deps = _Dependencies();
        final local = await deps.manager.createLocalCameraStream(
          useMicrophone: true,
        );
        deps.media.notifyPreviewReady();
        switch (failure) {
          case 'microphone':
            deps.media.microphoneStartError = StateError('capture failed');
          case 'connection':
            deps.stream.connectError = StateError('join failed');
          case 'generation':
            deps.stream.generationStartError = StateError('generation failed');
        }
        await expectLater(
          deps.manager.startGeneration(
            localStream: local,
            context: RealtimeContext(prompt: 'test'),
          ),
          throwsA(isA<XmaxError>()),
        );
        expect(deps.media.microphoneStarts, 1);
        expect(deps.media.microphoneStops, 1);
        expect(deps.media.microphoneActive, isFalse);
        expect(deps.media.currentTrack, same(local.videoTrack));
        expect(deps.media.stopCount, 0);
        expect(
          (await deps.manager.currentState).connectionState,
          RealtimeConnectionState.ready,
        );
        await deps.manager.close();
      },
    );
  }

  test(
    'closing during microphone startup cancels connection and releases capture',
    () async {
      final deps = _Dependencies();
      final local = await deps.manager.createLocalCameraStream(
        useMicrophone: true,
      );
      final gate = deps.media.microphoneStartGate = Completer<void>();
      final pending = expectLater(
        deps.manager.connect(localStream: local),
        throwsA(
          isA<XmaxError>().having(
            (error) => error.code,
            'code',
            XmaxErrorCode.cancelled,
          ),
        ),
      );
      for (var i = 0; i < 10 && !deps.media.microphoneActive; i++) {
        await Future<void>.delayed(Duration.zero);
      }
      expect(deps.media.microphoneActive, isTrue);
      final close = deps.manager.close();
      gate.complete();
      await close;
      await pending;
      expect(deps.media.microphoneActive, isFalse);
      expect(deps.media.microphoneStops, 1);
      expect(deps.media.currentTrack, isNull);
      expect(
        (await deps.manager.currentState).connectionState,
        RealtimeConnectionState.idle,
      );
    },
  );

  test(
    'microphone stop failure does not prevent disconnect and can retry on close',
    () async {
      final deps = _Dependencies();
      final local = await deps.manager.createLocalCameraStream(
        useMicrophone: true,
      );
      await deps.manager.connect(localStream: local);
      deps.media.microphoneStopError = StateError('stop failed');
      await deps.manager.disconnect();
      expect(deps.stream.disconnectCount, greaterThan(0));
      expect(deps.media.microphoneStops, 1);
      expect(deps.media.currentTrack, same(local.videoTrack));
      deps.media.microphoneStopError = null;
      await deps.manager.close();
      expect(deps.media.microphoneStops, 2);
      expect(deps.media.microphoneActive, isFalse);
    },
  );

  test(
    'external binding becomes ready without camera frames or view mounting',
    () async {
      final dependencies = _Dependencies();
      final manager = dependencies.manager;
      final states = <RealtimeConnectionState>[];
      await manager.setStateListener(
        (state) => states.add(state.connectionState),
      );
      final local = await manager.createExternalVideoStream(
        source: _ExternalSource(),
      );
      expect(states, [
        RealtimeConnectionState.idle,
        RealtimeConnectionState.preparing,
        RealtimeConnectionState.ready,
      ]);
      expect(local.videoTrack!.position, isNull);
      expect(await manager.currentCameraFormat, isNull);
      expect(await manager.remoteAudioVolume, 0);
      await expectLater(
        manager.createLocalCameraStream(),
        throwsA(isA<XmaxError>()),
      );
      await manager.stopLocalCameraStream();
      expect(
        (await manager.currentState).connectionState,
        RealtimeConnectionState.ready,
      );
      expect(dependencies.media.currentTrack, same(local.videoTrack));
      await manager.stopExternalVideoStream();
      expect(
        (await manager.currentState).connectionState,
        RealtimeConnectionState.idle,
      );
      await manager.close();
    },
  );

  test(
    'disconnect retains external input and camera operations do not stop its generation',
    () async {
      final dependencies = _Dependencies();
      final manager = dependencies.manager;
      final local = await manager.createExternalVideoStream(
        source: _ExternalSource(),
      );
      await manager.startGeneration(
        localStream: local,
        context: RealtimeContext(prompt: 'external'),
      );
      await expectLater(
        manager.stopExternalVideoStream(),
        throwsA(isA<XmaxError>()),
      );
      await expectLater(manager.switchCamera(), throwsA(isA<XmaxError>()));
      expect(
        (await manager.currentState).connectionState,
        RealtimeConnectionState.generating,
      );
      await manager.disconnect();
      expect(
        (await manager.currentState).connectionState,
        RealtimeConnectionState.ready,
      );
      expect(dependencies.media.currentTrack, same(local.videoTrack));
      await manager.close();
      expect(dependencies.media.currentTrack, isNull);
    },
  );

  for (final source in [
    RealtimeModel.x2_2.defaultCameraFormat,
    _Dependencies.format,
  ]) {
    test(
      'generation separates local, canvas, and returned sizes for $source',
      () async {
        final deps = _Dependencies();
        addTearDown(deps.manager.close);
        final local = await deps.manager.createLocalCameraStream(
          videoFormat: source,
        );
        await deps.manager.startGeneration(
          localStream: local,
          context: RealtimeContext(prompt: 'first'),
        );
        final expected = source.resized(width: 1080, height: 1920);
        final padded = source.width * 1920 != source.height * 1080;
        expect(deps.stream.generationFormats, [expected]);
        expect(deps.stream.generationPadding, [padded]);
        expect(deps.stream.generationTargets, [
          deps.connection.currentTargetSize,
        ]);
        expect(deps.media.interactionFormat, source);
        expect(local.videoTrack!.videoFormat, source);
        await deps.manager.startGeneration(
          context: RealtimeContext(prompt: 'second'),
        );
        expect(deps.stream.generationFormats, [expected, expected]);
        expect(deps.stream.generationPadding, [padded, padded]);
        expect(deps.stream.generationTargets, [
          deps.connection.currentTargetSize,
          null,
        ]);
        expect(deps.media.interactionFormat, source);
      },
    );
  }

  for (final enabled in [true, false]) {
    test('connection forwards model limits and adaptation=$enabled', () async {
      final deps = _Dependencies(isAdaptiveQualityEnabled: enabled);
      addTearDown(deps.manager.close);
      final local = await deps.manager.createLocalCameraStream();
      await deps.manager.connect(localStream: local);
      expect(deps.stream.preparedAdaptiveQuality, enabled);
      expect(deps.stream.qualityConfiguration!.minimumInputPixels, 200000);
    });
  }

  for (final position in CameraPosition.values) {
    test(
      'default camera creation uses model settings (position=$position)',
      () async {
        final deps = _Dependencies();
        final XmaxRealtimeManaging manager = deps.manager;
        addTearDown(manager.close);

        final local = position == CameraPosition.front
            ? await manager.createLocalCameraStream()
            : await manager.createLocalCameraStream(position: position);

        expect(
          local.videoTrack!.videoFormat,
          manager.configuration.model.defaultCameraFormat,
        );
        expect(local.videoTrack!.position, position);
        expect(deps.media.createCount, 1);
        expect(
          (await manager.currentState).connectionState,
          RealtimeConnectionState.preparing,
        );
        deps.media.notifyPreviewReady();
        expect(
          (await manager.currentState).connectionState,
          RealtimeConnectionState.ready,
        );
        expect(await manager.remoteAudioVolume, 0);
      },
    );
  }

  for (final (ratio, standardSize, flashSize) in const [
    (RealtimeCameraRatio.ratio16x9, (1920, 1080), (1280, 704)),
    (RealtimeCameraRatio.ratio9x16, (1080, 1920), (704, 1280)),
    (RealtimeCameraRatio.ratio1x1, (1408, 1408), (960, 960)),
    (RealtimeCameraRatio.ratio3x4, (1152, 1536), (768, 1024)),
    (RealtimeCameraRatio.ratio4x3, (1536, 1152), (1024, 768)),
  ]) {
    for (final model in RealtimeModel.values) {
      test('${model.value} resolves camera ratio ${ratio.name}', () async {
        final deps = _Dependencies(model: model);
        final XmaxRealtimeManaging manager = deps.manager;
        addTearDown(manager.close);
        final (width, height) = model.value.endsWith('-flash')
            ? flashSize
            : standardSize;
        final local = await manager.createLocalCameraStream(
          ratio: ratio,
          position: CameraPosition.back,
        );
        final expected = RealtimeVideoFormat(
          width: width,
          height: height,
          fps: 30,
        );
        expect(local.videoTrack!.videoFormat, expected);
        expect(await manager.currentCameraFormat, expected);
        expect(local.videoTrack!.position, CameraPosition.back);
        expect(deps.media.createCount, 1);
      });
    }
  }

  test(
    'explicit camera format preserves all settings with the convenience API',
    () async {
      final deps = _Dependencies();
      final XmaxRealtimeManaging manager = deps.manager;
      addTearDown(manager.close);
      const format = RealtimeVideoFormat(
        width: 1080,
        height: 1920,
        fps: 24,
        minimumBitrate: 900,
        maximumBitrate: 2000,
        encoderPreference: RealtimeVideoEncoderPreference.maintainQuality,
      );
      final local = await manager.createLocalCameraStream(videoFormat: format);
      expect(local.videoTrack!.videoFormat, same(format));
      expect(local.videoTrack!.position, CameraPosition.front);
    },
  );

  test(
    'conflicting camera inputs fail before preparing media and allow retry',
    () async {
      final deps = _Dependencies();
      final XmaxRealtimeManaging manager = deps.manager;
      addTearDown(manager.close);
      final states = <RealtimeConnectionState>[];
      await manager.setStateListener(
        (state) => states.add(state.connectionState),
      );

      await expectLater(
        manager.createLocalCameraStream(
          videoFormat: manager.configuration.model.defaultCameraFormat,
          ratio: RealtimeCameraRatio.ratio1x1,
        ),
        throwsA(
          isA<XmaxError>().having(
            (error) => error.code,
            'code',
            XmaxErrorCode.invalidConfiguration,
          ),
        ),
      );

      expect(deps.media.createCount, 0);
      expect(states, [RealtimeConnectionState.idle]);
      await manager.createLocalCameraStream();
      expect(deps.media.createCount, 1);
    },
  );

  test('default and ratio creation share lifecycle admission', () async {
    final deps = _Dependencies();
    final XmaxRealtimeManaging manager = deps.manager;
    addTearDown(manager.close);
    deps.media.createGate = Completer<void>();
    final creation = manager.createLocalCameraStream();
    await Future<void>.delayed(Duration.zero);

    await expectLater(
      manager.createLocalCameraStream(ratio: RealtimeCameraRatio.ratio1x1),
      throwsA(
        isA<XmaxError>().having(
          (error) => error.code,
          'code',
          XmaxErrorCode.invalidConfiguration,
        ),
      ),
    );

    deps.media.createGate!.complete();
    await creation;
    expect(deps.media.createCount, 1);
  });

  test(
    'updating Flash to 16:9 preserves the current encoding settings',
    () async {
      final deps = _Dependencies(model: RealtimeModel.x2_2_flash);
      final manager = deps.manager;
      addTearDown(manager.close);
      const portrait = RealtimeVideoFormat(
        width: 704,
        height: 1280,
        fps: 24,
        minimumBitrate: 900,
        maximumBitrate: 2000,
        encoderPreference: RealtimeVideoEncoderPreference.maintainQuality,
      );
      final local = await manager.createLocalCameraStream(
        videoFormat: portrait,
      );
      final track = local.videoTrack;
      deps.media.notifyPreviewReady();

      await manager.updateCameraFormat(ratio: RealtimeCameraRatio.ratio16x9);

      expect(
        await manager.currentCameraFormat,
        portrait.resized(width: 1280, height: 704),
      );
      expect(local.videoTrack, same(track));
    },
  );

  test(
    'camera formats update ready preview in place and reject connected changes',
    () async {
      final deps = _Dependencies();
      expect(await deps.manager.currentCameraFormat, isNull);
      await expectLater(
        deps.manager.updateCameraFormat(ratio: RealtimeCameraRatio.ratio1x1),
        throwsA(isA<XmaxError>()),
      );
      final local = await deps.manager.createLocalCameraStream(
        videoFormat: _Dependencies.format,
      );
      await expectLater(
        deps.manager.updateCameraFormat(ratio: RealtimeCameraRatio.ratio1x1),
        throwsA(isA<XmaxError>()),
      );
      deps.media.notifyPreviewReady();
      await deps.manager.updateCameraFormat(
        videoFormat: const RealtimeVideoFormat(
          width: 1920,
          height: 1080,
          fps: 24,
        ),
      );
      expect(
        await deps.manager.currentCameraFormat,
        const RealtimeVideoFormat(width: 1920, height: 1080, fps: 24),
      );
      expect(local.videoTrack, same(deps.media.track));
      expect(local.videoTrack!.videoFormat!.fps, _Dependencies.format.fps);
      expect(deps.media.stopCount, 0);
      await expectLater(
        deps.manager.updateCameraFormat(),
        throwsA(isA<XmaxError>()),
      );
      await expectLater(
        deps.manager.updateCameraFormat(
          videoFormat: _Dependencies.format,
          ratio: RealtimeCameraRatio.ratio1x1,
        ),
        throwsA(isA<XmaxError>()),
      );
      await deps.manager.connect(localStream: local);
      await expectLater(
        deps.manager.updateCameraFormat(ratio: RealtimeCameraRatio.ratio9x16),
        throwsA(isA<XmaxError>()),
      );
      await deps.manager.close();
      expect(await deps.manager.currentCameraFormat, isNull);
    },
  );

  test(
    'quality getters are connection scoped and setters require generation',
    () async {
      final deps = _Dependencies();
      expect(await deps.manager.uplinkQualityLevel, isNull);
      final local = await deps.manager.createLocalCameraStream(
        videoFormat: _Dependencies.format,
      );
      await deps.manager.connect(localStream: local);
      expect(await deps.manager.uplinkQualityLevel, RealtimeQualityLevel.l2);
      expect(await deps.manager.downlinkQualityLevel, RealtimeQualityLevel.l2);
      await expectLater(
        deps.manager.setUplinkQualityLevel(RealtimeQualityLevel.l1),
        throwsA(isA<XmaxError>()),
      );
      await deps.manager.startGeneration(context: RealtimeContext(prompt: 'a'));
      await deps.manager.setUplinkQualityLevel(RealtimeQualityLevel.l1);
      await deps.manager.setDownlinkQualityLevel(RealtimeQualityLevel.l4);
      expect(await deps.manager.uplinkQualityLevel, RealtimeQualityLevel.l1);
      expect(await deps.manager.downlinkQualityLevel, RealtimeQualityLevel.l4);
      deps.stream.disconnectGate = Completer<void>();
      final disconnect = deps.manager.disconnect();
      await Future<void>.delayed(Duration.zero);
      expect(await deps.manager.uplinkQualityLevel, isNull);
      expect(await deps.manager.downlinkQualityLevel, isNull);
      deps.stream.disconnectGate!.complete();
      await disconnect;
      await deps.manager.close();
    },
  );

  for (final disconnect in [false, true]) {
    test(
      'conceals remote surface before stopping native generation (disconnect=$disconnect)',
      () async {
        final deps = _Dependencies();
        final local = await deps.manager.createLocalCameraStream(
          videoFormat: _Dependencies.format,
        );
        await deps.manager.startGeneration(
          localStream: local,
          context: RealtimeContext(prompt: 'test'),
        );
        final stopCount = deps.stream.stopCount;
        deps.render.removalGate = Completer<void>();
        final stopping = disconnect
            ? deps.manager.disconnect()
            : deps.manager.stopGeneration();
        await deps.render.removalStarted.future;
        expect(deps.stream.stopCount, stopCount);
        expect(deps.stream.disconnectCount, 0);
        expect(deps.stream.generation, isTrue);
        deps.render.removalGate!.complete();
        await stopping;
        expect(deps.stream.stopCount, greaterThan(stopCount));
        expect(deps.stream.generation, isFalse);
        await deps.manager.close();
      },
    );
  }

  test(
    'replacement while waiting for the first frame cancels the old caller',
    () async {
      final deps = _Dependencies();
      deps.render.readyGate = Completer<void>();
      final local = await deps.manager.createLocalCameraStream(
        videoFormat: _Dependencies.format,
      );
      final first = deps.manager.startGeneration(
        localStream: local,
        context: RealtimeContext(prompt: 'first'),
      );
      final rejected = expectLater(
        first,
        throwsA(
          isA<XmaxError>().having(
            (e) => e.code,
            'code',
            XmaxErrorCode.cancelled,
          ),
        ),
      );
      await deps.render.waiting.future;
      deps.stream.secondGenerationStarted = Completer<void>();
      final second = deps.manager.startGeneration(
        context: RealtimeContext(prompt: 'second'),
      );
      await deps.stream.secondGenerationStarted!.future;
      expect(deps.stream.startedPrompts, ['first', 'second']);
      expect(deps.stream.updatedPrompts, isEmpty);
      expect(deps.stream.disconnectCount, 0);
      expect(deps.stream.audioActivations, 0);
      deps.render.readyGate!.complete();
      await second;
      await rejected;
      expect(
        (await deps.manager.currentState).connectionState,
        RealtimeConnectionState.generating,
      );
      expect(deps.stream.audioActivations, 1);
      await deps.manager.close();
    },
  );

  test(
    'first-frame timeout preserves failure and cleans up before returning',
    () async {
      final deps = _Dependencies();
      const error = XmaxError(
        code: XmaxErrorCode.timeout,
        message: 'Remote video first frame timed out',
      );
      deps.render.readyError = error;
      final local = await deps.manager.createLocalCameraStream(
        videoFormat: _Dependencies.format,
      );
      await expectLater(
        deps.manager.startGeneration(
          localStream: local,
          context: RealtimeContext(prompt: 'first'),
        ),
        throwsA(same(error)),
      );
      expect((await deps.manager.currentState).reason?.error, same(error));
      expect(deps.sessions.closedSessions, ['session-1']);
      expect(deps.stream.audioActivations, 0);
      expect(deps.media.currentTrack, isNotNull);
      await deps.manager.close();
    },
  );

  test(
    'stop cancels first-frame waiter and late readiness cannot restart audio',
    () async {
      final deps = _Dependencies();
      deps.render.readyGate = Completer<void>();
      final local = await deps.manager.createLocalCameraStream(
        videoFormat: _Dependencies.format,
      );
      final start = deps.manager.startGeneration(
        localStream: local,
        context: RealtimeContext(prompt: 'first'),
      );
      final cancelled = expectLater(
        start,
        throwsA(
          isA<XmaxError>().having(
            (e) => e.code,
            'code',
            XmaxErrorCode.cancelled,
          ),
        ),
      );
      await deps.render.waiting.future;
      await deps.manager.stopGeneration();
      await cancelled;
      deps.render.readyGate!.complete();
      await Future<void>.delayed(Duration.zero);
      expect(deps.stream.audioActivations, 0);
      expect(
        (await deps.manager.currentState).connectionState,
        RealtimeConnectionState.connected,
      );
      await deps.manager.close();
    },
  );

  test(
    'session deletion failure retains its ID in the terminal state',
    () async {
      final deps = _Dependencies();
      final local = await deps.manager.createLocalCameraStream(
        videoFormat: _Dependencies.format,
      );
      await deps.manager.connect(localStream: local);
      deps.sessions.closeError = StateError('delete failed');
      await deps.manager.disconnect();
      final state = await deps.manager.currentState;
      expect(state.connectionState, RealtimeConnectionState.ready);
      expect(state.sessionID, 'session-1');
      expect(deps.sessions.closedSessions, ['session-1']);
      await deps.manager.close();
    },
  );

  test(
    'media failure escalates an in-flight disconnect to full teardown',
    () async {
      final dependencies = _Dependencies();
      final manager = dependencies.manager;
      final local = await manager.createLocalCameraStream(
        videoFormat: _Dependencies.format,
      );
      await manager.connect(localStream: local);
      final gate = Completer<void>();
      dependencies.stream.disconnectGate = gate;
      final disconnect = manager.disconnect();
      const error = XmaxError(
        code: XmaxErrorCode.rtcError,
        message: 'media failed',
      );
      final closed = Completer<void>();
      await manager.setStateListener((state) {
        if (state.connectionState == RealtimeConnectionState.idle &&
            state.reason?.error == error &&
            !closed.isCompleted) {
          closed.complete();
        }
      });
      dependencies.errors.forward(error, scope: RealtimeFailureScope.all);
      await Future<void>.delayed(Duration.zero);
      gate.complete();
      await disconnect;
      await closed.future;
      expect(dependencies.media.stopCount, 1);
      expect(dependencies.sessions.closedSessions, ['session-1']);
    },
  );

  test(
    'start failure releases session and publishes failure while keeping preview',
    () async {
      final dependencies = _Dependencies();
      final manager = dependencies.manager;
      final local = await manager.createLocalCameraStream(
        videoFormat: _Dependencies.format,
      );
      await manager.connect(localStream: local);
      const error = XmaxError(
        code: XmaxErrorCode.timeout,
        message: 'SEI timeout',
      );
      dependencies.stream.generationStartError = error;
      dependencies.stream.stopGenerationError = StateError('stop failed');
      dependencies.stream.disconnectError = StateError('leave failed');

      await expectLater(
        manager.startGeneration(context: RealtimeContext(prompt: 'animate')),
        throwsA(same(error)),
      );
      final state = await manager.currentState;
      expect(state.connectionState, RealtimeConnectionState.ready);
      expect(state.reason?.error, same(error));
      expect(dependencies.stream.disconnectCount, 1);
      expect(dependencies.sessions.closedSessions, ['session-1']);
      expect(dependencies.media.stopCount, 0);
      expect(dependencies.media.currentTrack, isNotNull);
      await manager.close();
    },
  );

  test(
    'invalid first context and running condition failure do not disconnect',
    () async {
      final dependencies = _Dependencies();
      final manager = dependencies.manager;
      final local = await manager.createLocalCameraStream(
        videoFormat: _Dependencies.format,
      );
      await manager.connect(localStream: local);
      await expectLater(manager.startGeneration(), throwsA(isA<XmaxError>()));
      expect(
        (await manager.currentState).connectionState,
        RealtimeConnectionState.connected,
      );
      expect(dependencies.sessions.closedSessions, isEmpty);

      await manager.startGeneration(
        context: RealtimeContext(prompt: 'initial'),
      );
      dependencies.stream.updateError = StateError('change_condition failed');
      await expectLater(
        manager.startGeneration(
          context: RealtimeContext(prompt: 'new condition'),
        ),
        throwsA(isA<XmaxError>()),
      );
      final state = await manager.currentState;
      expect(state.connectionState, RealtimeConnectionState.generating);
      expect(state.reason?.error, isNull);
      expect(dependencies.stream.disconnectCount, 0);
      await manager.close();
    },
  );

  test(
    'failed connection rollback deletes session even when RTC leave fails',
    () async {
      final dependencies = _Dependencies();
      final manager = dependencies.manager;
      final local = await manager.createLocalCameraStream(
        videoFormat: _Dependencies.format,
      );
      const error = XmaxError(
        code: XmaxErrorCode.rtcError,
        message: 'join failed',
      );
      dependencies.stream.connectError = error;
      dependencies.stream.disconnectError = StateError('leave failed');
      await expectLater(
        manager.connect(localStream: local),
        throwsA(same(error)),
      );
      expect(dependencies.sessions.closedSessions, ['session-1']);
      expect((await manager.currentState).reason?.error, same(error));
      await manager.close();
    },
  );

  test(
    'old heartbeat and queued room failure cannot terminate a new session',
    () async {
      final dependencies = _Dependencies();
      final manager = dependencies.manager;
      final local = await manager.createLocalCameraStream(
        videoFormat: _Dependencies.format,
      );
      await manager.connect(localStream: local);
      await manager.startGeneration(
        context: RealtimeContext(prompt: 'initial'),
      );
      final oldHeartbeat = dependencies.sessions._heartbeatFailureHandler!;
      const error = XmaxError(
        code: XmaxErrorCode.rtcError,
        message: 'old room',
      );
      dependencies.errors.forward(error);
      await manager.disconnect();
      // The fake deliberately reuses the ID: identity alone is insufficient.
      await manager.connect(localStream: local);
      await oldHeartbeat('session-1', error);
      expect(
        (await manager.currentState).connectionState,
        RealtimeConnectionState.connected,
      );
      expect(dependencies.sessions.closedSessions, ['session-1']);
      await manager.close();
    },
  );

  test(
    'connection-only failure does not destroy an unconnected camera',
    () async {
      final dependencies = _Dependencies();
      final manager = dependencies.manager;
      await manager.createLocalCameraStream(videoFormat: _Dependencies.format);
      dependencies.media.notifyPreviewReady();
      dependencies.errors.forward(
        const XmaxError(code: XmaxErrorCode.rtcError, message: 'room failure'),
      );
      await Future<void>.delayed(Duration.zero);
      expect(
        (await manager.currentState).connectionState,
        RealtimeConnectionState.ready,
      );
      expect(dependencies.media.stopCount, 0);
      await manager.close();
    },
  );

  for (final connected in <bool>[false, true]) {
    test(
      'runtime failure reaches state listener (connected=$connected)',
      () async {
        final dependencies = _Dependencies();
        final manager = dependencies.manager;
        final stream = await manager.createLocalCameraStream(
          videoFormat: _Dependencies.format,
        );
        dependencies.media.notifyPreviewReady();
        if (connected) await manager.connect(localStream: stream);
        const error = XmaxError(
          code: XmaxErrorCode.rtcError,
          message: 'RTC failed',
        );
        final failed = Completer<RealtimeState>();
        await manager.setStateListener((state) {
          if (state.reason?.error == error && !failed.isCompleted) {
            failed.complete(state);
          }
        });
        dependencies.errors.forward(
          error,
          scope: connected
              ? RealtimeFailureScope.connection
              : RealtimeFailureScope.all,
        );
        final state = await failed.future;
        expect(
          state.connectionState,
          connected
              ? RealtimeConnectionState.ready
              : RealtimeConnectionState.idle,
        );
        expect(state.reason?.error, same(error));
        expect(dependencies.media.stopCount, connected ? 0 : 1);
        await manager.close();
      },
    );
  }

  test('method errors do not invoke the internal runtime failure handler', () {
    final handler = XmaxRealtimeErrorManager();
    handler.setFailureHandler(
      (_, _, _) async => fail('Unexpected runtime failure'),
    );
    const error = XmaxError(
      code: XmaxErrorCode.rtcError,
      message: 'RTC failed',
    );

    expect(handler.report(error), same(error));
  });

  test('realtime manager follows iOS camera generation lifecycle', () async {
    final dependencies = _Dependencies();
    final manager = dependencies.manager;
    final states = <RealtimeConnectionState>[];
    await manager.setStateListener(
      (state) => states.add(state.connectionState),
    );

    final localStream = await manager.createLocalCameraStream(
      videoFormat: _Dependencies.format,
    );
    expect(
      (await manager.currentState).connectionState,
      RealtimeConnectionState.preparing,
    );
    dependencies.media.notifyPreviewReady();
    final remoteStream = await manager.startGeneration(
      localStream: localStream,
      context: RealtimeContext(prompt: 'animate naturally'),
    );

    expect(remoteStream?.id, 'stream-remote');
    expect(
      (await manager.currentState).connectionState,
      RealtimeConnectionState.generating,
    );
    expect(states, <RealtimeConnectionState>[
      RealtimeConnectionState.idle,
      RealtimeConnectionState.preparing,
      RealtimeConnectionState.ready,
      RealtimeConnectionState.connecting,
      RealtimeConnectionState.connected,
      RealtimeConnectionState.generating,
    ]);

    await manager.stopGeneration();
    expect(
      (await manager.currentState).connectionState,
      RealtimeConnectionState.connected,
    );
    await manager.disconnect();
    expect(
      (await manager.currentState).connectionState,
      RealtimeConnectionState.ready,
    );
    expect(states.skip(6), <RealtimeConnectionState>[
      RealtimeConnectionState.connected,
      RealtimeConnectionState.disconnecting,
      RealtimeConnectionState.ready,
    ]);
    expect((await manager.currentState).reason, RealtimeReason.normal);
    expect(dependencies.media.stopCount, 0);
    await manager.close();
    expect(dependencies.media.stopCount, 1);
    expect(
      await manager.currentState,
      const RealtimeState(
        connectionState: RealtimeConnectionState.idle,
        sessionID: 'session-1',
        reason: RealtimeReason.normal,
      ),
    );
  });

  test('audio volume validation reports the same public error', () async {
    final manager = _Dependencies().manager;
    final states = <RealtimeState>[];
    await manager.setStateListener(states.add);

    await expectLater(
      manager.setRemoteAudioVolume(double.nan),
      throwsA(
        isA<XmaxError>().having(
          (error) => error.code,
          'code',
          XmaxErrorCode.invalidConfiguration,
        ),
      ),
    );
    expect(states.every((state) => state.reason == null), isTrue);
  });

  test(
    'camera preparation waits for preview and disconnect preserves it',
    () async {
      final dependencies = _Dependencies();
      final manager = dependencies.manager;
      final localStream = await manager.createLocalCameraStream(
        videoFormat: _Dependencies.format,
      );

      expect(
        (await manager.currentState).connectionState,
        RealtimeConnectionState.preparing,
      );
      await manager.disconnect();
      expect(
        (await manager.currentState).connectionState,
        RealtimeConnectionState.preparing,
      );

      dependencies.media.notifyPreviewReady();
      expect(
        (await manager.currentState).connectionState,
        RealtimeConnectionState.ready,
      );
      var lateReadyNotifications = 0;
      await manager.setStateListener((state) {
        if (state.connectionState == RealtimeConnectionState.ready) {
          lateReadyNotifications += 1;
        }
      });
      expect(lateReadyNotifications, 1);

      await manager.connect(localStream: localStream);
      await manager.disconnect();
      expect((await manager.currentState).reason, RealtimeReason.normal);
      expect(
        (await manager.currentState).connectionState,
        RealtimeConnectionState.ready,
      );

      await manager.stopLocalCameraStream();
      expect(
        await manager.currentState,
        const RealtimeState(connectionState: RealtimeConnectionState.idle),
      );
      dependencies.media.notifyPreviewReady();
      expect(
        (await manager.currentState).connectionState,
        RealtimeConnectionState.idle,
      );
    },
  );

  test(
    'camera creation failure returns idle and reports the method error',
    () async {
      final dependencies = _Dependencies();
      final manager = dependencies.manager;
      dependencies.media.createError = StateError('camera unavailable');
      final states = <RealtimeState>[];
      await manager.setStateListener(states.add);

      await expectLater(
        manager.createLocalCameraStream(videoFormat: _Dependencies.format),
        throwsA(isA<XmaxError>()),
      );

      expect(
        states.map((state) => state.connectionState),
        <RealtimeConnectionState>[
          RealtimeConnectionState.idle,
          RealtimeConnectionState.preparing,
          RealtimeConnectionState.idle,
        ],
      );
      expect(states.last.reason, isNull);
    },
  );

  test('late preview callback never regresses a connected state', () async {
    final dependencies = _Dependencies();
    final manager = dependencies.manager;
    final localStream = await manager.createLocalCameraStream(
      videoFormat: _Dependencies.format,
    );
    await manager.connect(localStream: localStream);

    dependencies.media.notifyPreviewReady();
    expect(
      (await manager.currentState).connectionState,
      RealtimeConnectionState.connected,
    );
  });

  test(
    'connection failure retains camera and reports the failure reason',
    () async {
      final dependencies = _Dependencies();
      final manager = dependencies.manager;
      final localStream = await manager.createLocalCameraStream(
        videoFormat: _Dependencies.format,
      );
      dependencies.media.notifyPreviewReady();
      dependencies.stream.connectError = StateError('room join failed');

      await expectLater(
        manager.connect(localStream: localStream),
        throwsA(isA<XmaxError>()),
      );

      final state = await manager.currentState;
      expect(state.connectionState, RealtimeConnectionState.ready);
      expect(state.reason?.error?.message, contains('room join failed'));
      expect(dependencies.media.currentTrack, isNotNull);
    },
  );

  test('heartbeat failure returns to ready with the failure reason', () async {
    final dependencies = _Dependencies();
    final manager = dependencies.manager;
    final localStream = await manager.createLocalCameraStream(
      videoFormat: _Dependencies.format,
    );
    dependencies.media.notifyPreviewReady();
    await manager.connect(localStream: localStream);

    await manager.startGeneration(context: RealtimeContext(prompt: 'test'));
    await dependencies.sessions.failHeartbeat(StateError('heartbeat stopped'));

    final state = await manager.currentState;
    expect(state.connectionState, RealtimeConnectionState.ready);
    expect(state.reason?.error?.message, contains('heartbeat stopped'));
    expect(dependencies.media.currentTrack, isNotNull);
  });

  test(
    'explicit disconnect reason is retained until the next operation',
    () async {
      final dependencies = _Dependencies();
      final manager = dependencies.manager;
      final localStream = await manager.createLocalCameraStream(
        videoFormat: _Dependencies.format,
      );
      dependencies.media.notifyPreviewReady();
      await manager.connect(localStream: localStream);

      await manager.disconnect(reason: RealtimeReason.orientationChanged);
      expect(
        (await manager.currentState).reason,
        RealtimeReason.orientationChanged,
      );
      expect(
        (await manager.currentState).connectionState,
        RealtimeConnectionState.ready,
      );

      await manager.connect(localStream: localStream);
      expect((await manager.currentState).reason, isNull);
    },
  );

  test('close cancels and cleans up an in-flight camera creation', () async {
    final dependencies = _Dependencies();
    final manager = dependencies.manager;
    final gate = Completer<void>();
    dependencies.media.createGate = gate;

    final creation = manager.createLocalCameraStream(
      videoFormat: _Dependencies.format,
    );
    final creationExpectation = expectLater(
      creation,
      throwsA(
        isA<XmaxError>().having(
          (error) => error.code,
          'code',
          XmaxErrorCode.cancelled,
        ),
      ),
    );
    expect(
      (await manager.currentState).connectionState,
      RealtimeConnectionState.preparing,
    );

    final closing = manager.close();
    gate.complete();
    await Future.wait(<Future<void>>[creationExpectation, closing]);

    expect(dependencies.media.stopCount, 1);
    expect(dependencies.media.currentTrack, isNull);
    expect(
      await manager.currentState,
      const RealtimeState(
        connectionState: RealtimeConnectionState.idle,
        reason: RealtimeReason.normal,
      ),
    );
  });

  test(
    'camera-only local audio volume matches the iOS no-player contract',
    () async {
      final manager =
          XmaxClient(
            configuration: XmaxConfiguration(apiKey: 'test-key'),
          ).createRealtimeManager(
            configuration: const RealtimeConfiguration(
              model: RealtimeModel.x2_2,
            ),
          );

      expect(await manager.localAudioVolume, 0.45);
      expect(await manager.remoteAudioVolume, 1.0);
      for (final value in <double>[0, 0.5, 1]) {
        await manager.setLocalAudioVolume(value);
        expect(await manager.localAudioVolume, 0.45);
      }
      for (final value in <double>[
        -0.01,
        1.01,
        double.nan,
        double.infinity,
        double.negativeInfinity,
      ]) {
        await expectLater(
          manager.setLocalAudioVolume(value),
          throwsA(isA<XmaxError>()),
        );
        await expectLater(
          manager.setRemoteAudioVolume(value),
          throwsA(isA<XmaxError>()),
        );
      }
      expect(await manager.localAudioVolume, 0.45);
      expect(await manager.remoteAudioVolume, 1.0);
    },
  );

  test('camera switch stops and restores an active generation', () async {
    final dependencies = _Dependencies();
    final manager = dependencies.manager;
    final localStream = await manager.createLocalCameraStream(
      videoFormat: _Dependencies.format,
    );
    await manager.startGeneration(
      localStream: localStream,
      context: RealtimeContext(prompt: 'cached condition'),
      faceRestoration: true,
    );

    final switchedStream = await manager.switchCamera();

    expect(switchedStream, same(localStream));
    expect(dependencies.media.switchCount, 1);
    expect(dependencies.stream.faceRestorations, [true, true]);
    expect(dependencies.stream.startedPrompts, <String>[
      'cached condition',
      'cached condition',
    ]);
    expect(
      (await manager.currentState).connectionState,
      RealtimeConnectionState.generating,
    );
  });

  test(
    'remote volume resets on camera creation, not stop or disconnect',
    () async {
      final dependencies = _Dependencies();
      final manager = dependencies.manager;
      expect(await manager.remoteAudioVolume, 1);
      await manager.setRemoteAudioVolume(0.83);
      final local = await manager.createLocalCameraStream(
        videoFormat: _Dependencies.format,
      );
      expect(await manager.remoteAudioVolume, 0);
      expect(await manager.localAudioVolume, 0.45);
      await manager.setLocalAudioVolume(0.9);
      expect(await manager.localAudioVolume, 0.45);
      await manager.setRemoteAudioVolume(0.634);
      expect(await manager.remoteAudioVolume, 0.63);
      await manager.startGeneration(
        localStream: local,
        context: RealtimeContext(prompt: 'test'),
      );
      await manager.stopGeneration();
      expect(await manager.remoteAudioVolume, 0.63);
      await manager.switchCamera();
      expect(await manager.remoteAudioVolume, 0.63);
      await manager.disconnect();
      expect(await manager.remoteAudioVolume, 0.63);
      await manager.stopLocalCameraStream();
      expect(await manager.remoteAudioVolume, 0.63);
      await manager.createLocalCameraStream(videoFormat: _Dependencies.format);
      expect(await manager.remoteAudioVolume, 0);
      await manager.setRemoteAudioVolume(0.75);
      await manager.close();
      expect(await manager.remoteAudioVolume, 0.75);
      await manager.createLocalCameraStream(videoFormat: _Dependencies.format);
      expect(await manager.remoteAudioVolume, 0);
      await manager.close();
    },
  );

  test(
    'failed camera creation preserves previously configured volume',
    () async {
      final dependencies = _Dependencies();
      final manager = dependencies.manager;
      await manager.setRemoteAudioVolume(0.8);
      dependencies.media.createError = StateError('camera failed');
      await expectLater(
        manager.createLocalCameraStream(videoFormat: _Dependencies.format),
        throwsA(isA<XmaxError>()),
      );
      expect(await manager.remoteAudioVolume, 0.8);
      await manager.close();
    },
  );

  test('generation restore failure is returned to the caller', () async {
    final dependencies = _Dependencies();
    final manager = dependencies.manager;
    final localStream = await manager.createLocalCameraStream(
      videoFormat: _Dependencies.format,
    );
    await manager.startGeneration(
      localStream: localStream,
      context: RealtimeContext(prompt: 'cached condition'),
    );
    dependencies.stream.generationStartError = StateError('restore failed');

    await expectLater(
      manager.switchCamera(),
      throwsA(
        isA<XmaxError>()
            .having((error) => error.code, 'code', XmaxErrorCode.internalError)
            .having(
              (error) => error.message,
              'message',
              contains('restore failed'),
            ),
      ),
    );
  });

  test('serializes generation updates without disconnecting', () async {
    final dependencies = _Dependencies();
    final manager = dependencies.manager;
    final reportedErrors = <XmaxError>[];
    await manager.setStateListener((state) {
      final error = state.reason?.error;
      if (error != null) reportedErrors.add(error);
    });
    final localStream = await manager.createLocalCameraStream(
      videoFormat: _Dependencies.format,
    );

    await manager.startGeneration(
      localStream: localStream,
      context: RealtimeContext(prompt: 'initial'),
    );

    final firstUpdateStarted = Completer<void>();
    final releaseFirstUpdate = Completer<void>();
    dependencies.stream
      ..firstUpdateStarted = firstUpdateStarted
      ..updateGate = releaseFirstUpdate;

    final firstUpdate = manager.startGeneration(
      context: RealtimeContext(prompt: 'reference-a'),
    );
    final firstCancelled = expectLater(
      firstUpdate,
      throwsA(
        isA<XmaxError>().having((e) => e.code, 'code', XmaxErrorCode.cancelled),
      ),
    );
    await firstUpdateStarted.future;

    final secondUpdate = manager.startGeneration(
      context: RealtimeContext(prompt: 'reference-b'),
    );
    await Future<void>.delayed(Duration.zero);

    expect(dependencies.stream.updatedPrompts, <String>['reference-a']);

    releaseFirstUpdate.complete();
    await secondUpdate;
    await firstCancelled;

    expect(dependencies.stream.updatedPrompts, <String>[
      'reference-a',
      'reference-b',
    ]);
    expect(dependencies.stream.disconnectCount, 0);
    expect(reportedErrors, isEmpty);
    expect(
      (await manager.currentState).connectionState,
      RealtimeConnectionState.generating,
    );
  });

  test(
    'a newer request supersedes a generation waiting for stream confirmation',
    () async {
      final dependencies = _Dependencies();
      final manager = dependencies.manager;
      final reportedErrors = <XmaxError>[];
      await manager.setStateListener((state) {
        final error = state.reason?.error;
        if (error != null) reportedErrors.add(error);
      });
      final localStream = await manager.createLocalCameraStream(
        videoFormat: _Dependencies.format,
      );
      final firstStarted = Completer<void>();
      final secondStarted = Completer<void>();
      dependencies.stream
        ..autoConfirmGeneration = false
        ..firstGenerationStarted = firstStarted
        ..secondGenerationStarted = secondStarted;

      final firstGeneration = manager.startGeneration(
        localStream: localStream,
        context: RealtimeContext(prompt: 'reference-a'),
      );
      final firstExpectation = expectLater(
        firstGeneration,
        throwsA(
          isA<XmaxError>().having(
            (error) => error.code,
            'code',
            XmaxErrorCode.cancelled,
          ),
        ),
      );
      await firstStarted.future;

      final secondGeneration = manager.startGeneration(
        context: RealtimeContext(prompt: 'reference-b'),
      );
      await secondStarted.future;

      expect(dependencies.stream.startedPrompts, <String>[
        'reference-a',
        'reference-b',
      ]);
      expect(dependencies.stream.disconnectCount, 0);
      expect(reportedErrors, isEmpty);

      dependencies.stream.confirmGeneration();
      await secondGeneration;
      await firstExpectation;

      expect(
        (await manager.currentState).connectionState,
        RealtimeConnectionState.generating,
      );
    },
  );
}

final class _Dependencies {
  _Dependencies({
    RealtimeModel model = RealtimeModel.x2_2,
    bool isAdaptiveQualityEnabled = true,
    int Function()? now,
  }) {
    connection = XmaxRealtimeConnectionManager(
      sessionService: sessions,
      interactionController: media,
      renderController: render,
      streamController: stream,
      now: now,
    );
    generation = XmaxRealtimeGenerationManager(
      interactionController: media,
      streamController: stream,
      renderController: render,
      taskIDGenerator: () => 'task-test',
    );
    manager = XmaxRealtimeManager.internal(
      configuration: RealtimeConfiguration(
        model: model,
        isAdaptiveQualityEnabled: isAdaptiveQualityEnabled,
      ),
      mediaController: media,
      streamController: stream,
      connectionManager: connection,
      generationManager: generation,
      errorManager: errors,
    );
  }

  static const format = RealtimeVideoFormat(width: 832, height: 1472, fps: 24);
  final media = _FakeMedia();
  final stream = _FakeStream();
  final render = _FakeRender();
  final sessions = _FakeSessions();
  final errors = XmaxRealtimeErrorManager();
  late final XmaxRealtimeConnectionManager connection;
  late final XmaxRealtimeGenerationManager generation;
  late final XmaxRealtimeManager manager;
}

final class _FakeMedia implements MediaControlling {
  bool useMicrophone = false;
  bool microphoneActive = false;
  int microphoneStarts = 0;
  int microphoneStops = 0;
  Object? microphoneStartError;
  Object? microphoneStopError;
  Completer<void>? microphoneStartGate;

  @override
  Future<void> startMicrophoneCapture() async {
    if (!useMicrophone ||
        !_active ||
        externalStream != null ||
        microphoneActive) {
      return;
    }
    microphoneStarts++;
    microphoneActive = true;
    await microphoneStartGate?.future;
    if (microphoneStartError case final error?) throw error;
  }

  @override
  Future<void> stopMicrophoneCapture() async {
    if (!microphoneActive) return;
    microphoneStops++;
    if (microphoneStopError case final error?) throw error;
    microphoneActive = false;
  }

  @override
  Future<RealtimeMediaStream> createExternalVideoStream({
    required RealtimeExternalVideoSource source,
    Future<void>? cancellation,
  }) async {
    createCount++;
    await createGate?.future;
    if (createError case final error?) throw error;
    externalStream = createRealtimeMediaStream(
      id: 'external',
      videoTrack: createRealtimeVideoTrack(
        id: 'external0',
        videoFormat: source.videoFormat,
      ),
    );
    _active = true;
    return externalStream!;
  }

  @override
  Future<void> stopExternalVideoStream() async {
    if (externalStream == null) return;
    externalStream = null;
    _active = false;
  }

  RealtimeMediaStream? externalStream;

  @override
  Future<void> updateCameraFormat(RealtimeVideoFormat videoFormat) async {
    updateRealtimeVideoTrack(track: track, videoFormat: videoFormat);
  }

  _FakeMedia() {
    track = createRealtimeVideoTrack(
      id: 'video0',
      videoFormat: _Dependencies.format,
      position: CameraPosition.front,
    );
    stream = createRealtimeMediaStream(id: 'stream-local', videoTrack: track);
  }

  late final RealtimeVideoTrack track;
  late final RealtimeMediaStream stream;
  bool _active = false;
  RealtimeCameraPreviewReadyListener? _previewReadyListener;
  Object? createError;
  int createCount = 0;
  Completer<void>? createGate;
  int stopCount = 0;
  int switchCount = 0;

  @override
  RealtimeVideoFormat? get currentVideoFormat => currentTrack?.videoFormat;
  @override
  RealtimeVideoTrack? get currentTrack =>
      _active ? externalStream?.videoTrack ?? track : null;
  @override
  bool get hasAudio => _active && useMicrophone;

  @override
  Future<double> get localAudioVolume async => 0.45;
  @override
  Future<RealtimeMediaStream> createLocalCameraStream({
    required RealtimeVideoFormat videoFormat,
    required CameraPosition position,
    bool useMicrophone = false,
    Future<void>? cancellation,
  }) async {
    this.useMicrophone = useMicrophone;
    createCount++;
    await createGate?.future;
    if (createError case final error?) throw error;
    updateRealtimeVideoTrack(
      track: track,
      videoFormat: videoFormat,
      position: position,
    );
    _active = true;
    return stream;
  }

  @override
  bool owns(RealtimeMediaStream stream) =>
      _active && identical(externalStream ?? this.stream, stream);
  @override
  Future<void> setLocalAudioVolume(double volume) async {}
  @override
  void setCameraPreviewReadyListener(
    RealtimeCameraPreviewReadyListener? listener,
  ) => _previewReadyListener = listener;

  void notifyPreviewReady() => _previewReadyListener?.call();

  RealtimeVideoFormat? interactionFormat;
  @override
  void startInteraction({
    required String taskID,
    required RealtimeVideoFormat videoFormat,
  }) {
    interactionFormat = videoFormat;
  }

  @override
  void stopInteraction() {}
  @override
  Future<void> stopLocalCameraStream() async {
    if (externalStream != null) return;
    stopCount += 1;
    _active = false;
  }

  @override
  Future<void> stopLocalStream() async {
    externalStream = null;
    stopCount += 1;
    _active = false;
  }

  @override
  void submitInteraction(InteractionFrame frame) {}
  @override
  Future<RealtimeMediaStream> switchCamera() async {
    switchCount += 1;
    return stream;
  }
}

class _ExternalSource extends RealtimeExternalVideoSource {
  @override
  RealtimeVideoFormat get videoFormat =>
      const RealtimeVideoFormat(width: 800, height: 800, fps: 30);
  @override
  Future<void> start({required RealtimeExternalFrameSink sink}) async {}
  @override
  Future<void> stop() async {}
}

final class _FakeStream implements StreamControlling {
  QualityConfiguration? configuration;

  @override
  QualityConfiguration? get qualityConfiguration => configuration;

  @override
  Future<void> completeQuality(
    RealtimeQualityLevel level, {
    required bool downlink,
    required bool success,
  }) async {
    if (!success) return;
    final current = configuration!;
    configuration = QualityConfiguration(
      baseline: current.baseline,
      uplinkLevel: downlink ? current.uplinkLevel : level,
      downlinkLevel: downlink ? level : current.downlinkLevel,
      minimumInputPixels: current.minimumInputPixels,
    );
  }

  final faceRestorations = <bool>[];
  final generationFormats = <RealtimeVideoFormat>[];
  final generationPadding = <bool>[];
  final generationTargets = <Size?>[];
  Size? resultTarget;
  bool? preparedAdaptiveQuality;
  @override
  void setAdaptiveQualityListener(
    void Function(RealtimeNetworkQuality, double)? listener,
  ) {}
  @override
  QualityChange proposeQuality(
    RealtimeNetworkQuality quality,
    double sampledAt,
  ) => const QualityChange();
  @override
  void resetQualitySamples() {}
  @override
  Future<void> prepareQuality({
    required RealtimeVideoFormat baseline,
    required String model,
    int minimumInputPixels = 0,
    bool isAdaptiveQualityEnabled = true,
  }) async {
    preparedAdaptiveQuality = isAdaptiveQualityEnabled;
    configuration = QualityConfiguration(
      baseline: baseline,
      uplinkLevel: RealtimeQualityLevel.l2,
      downlinkLevel: RealtimeQualityLevel.l2,
      minimumInputPixels: minimumInputPixels,
    );
  }

  @override
  void setUplinkVideoStatisticsListener(
    UplinkVideoStatisticsListener? listener,
  ) {}
  @override
  void setDownlinkVideoStatisticsListener(
    DownlinkVideoStatisticsListener? listener,
  ) {}
  int stopCount = 0;
  int audioActivations = 0;
  @override
  double remoteAudioVolume = 1;
  bool generation = false;
  bool autoConfirmGeneration = true;
  int disconnectCount = 0;
  final List<String> startedPrompts = <String>[];
  final List<String> updatedPrompts = <String>[];
  Completer<void>? firstGenerationStarted;
  Completer<void>? secondGenerationStarted;
  Completer<void>? _generationConfirmation;
  Completer<void>? firstUpdateStarted;
  Completer<void>? updateGate;
  Object? generationStartError;
  Object? connectError;
  Object? disconnectError;
  Completer<void>? disconnectGate;
  Object? stopGenerationError;
  Object? updateError;
  @override
  bool get hasGenerationTask => generation;
  @override
  Future<void> activateRemoteAudio() async {
    audioActivations++;
  }

  @override
  Future<GenerationStartConfirmation> beginGeneration({
    required String taskID,
    required RealtimeVideoFormat videoFormat,
    required RealtimeContext context,
    Size? targetSize,
    bool faceRestoration = false,
    bool paddingContain = false,
    Future<void>? cancellation,
  }) async {
    final startError = generationStartError;
    if (startError != null) throw startError;

    generation = true;
    generationFormats.add(videoFormat);
    generationPadding.add(paddingContain);
    generationTargets.add(targetSize);
    startedPrompts.add(context.prompt);
    faceRestorations.add(faceRestoration);

    if (startedPrompts.length == 1) {
      firstGenerationStarted?.complete();
    } else if (startedPrompts.length == 2) {
      secondGenerationStarted?.complete();
    }

    final confirmation = Completer<void>();
    _generationConfirmation = confirmation;
    if (autoConfirmGeneration) {
      confirmation.complete();
    }

    return GenerationStartConfirmation(
      value: confirmation.future,
      onCancel: () {
        if (!confirmation.isCompleted) {
          confirmation.completeError(
            const XmaxError(
              code: XmaxErrorCode.cancelled,
              message: 'Realtime generation start cancelled',
            ),
          );
        }
      },
    );
  }

  void confirmGeneration() {
    final confirmation = _generationConfirmation;
    if (confirmation != null && !confirmation.isCompleted) {
      confirmation.complete();
    }
  }

  @override
  Future<void> connect({
    required RealtimeSessionConnection connection,
    required void Function() ensureActive,
  }) async {
    if (connectError case final error?) throw error;
    ensureActive();
  }

  @override
  Future<void> disconnect() async {
    disconnectCount += 1;
    await disconnectGate?.future;
    generation = false;
    if (disconnectError case final error?) throw error;
  }

  @override
  Future<void> sendTracks({
    required String taskID,
    required List<RealtimePoint> points,
  }) async {}
  @override
  Future<void> changeTargetSize({
    required String taskID,
    required Size targetSize,
    required void Function() ensureActive,
  }) async => ensureActive();
  @override
  void setNetworkQualityListener(RealtimeNetworkQualityListener? listener) {}
  @override
  Future<void> setRemoteAudioVolume(double volume) async {
    remoteAudioVolume = (volume * 100).round() / 100;
  }

  @override
  Future<void> setVideoEncoderConfig(RealtimeVideoFormat videoFormat) async {}
  @override
  Future<void> stopGeneration({required String taskID}) async {
    stopCount++;
    generation = false;
    if (stopGenerationError case final error?) throw error;
  }

  @override
  Future<void> updateGeneration({
    required String taskID,
    required RealtimeVideoFormat videoFormat,
    required RealtimeContext context,
    Size? targetSize,
    bool faceRestoration = false,
    bool paddingContain = false,
  }) async {
    updatedPrompts.add(context.prompt);
    generationFormats.add(videoFormat);
    generationPadding.add(paddingContain);
    generationTargets.add(targetSize);
    if (updateError case final error?) throw error;
    final started = firstUpdateStarted;
    if (started != null && !started.isCompleted) {
      started.complete();
    }
    await updateGate?.future;
  }
}

final class _FakeRender implements RenderControlling {
  @override
  Future<void> setRemoteMediaFrameListener(
    RealtimeMediaFrameListener? listener,
  ) async {}
  Completer<void>? removalGate;
  final removalStarted = Completer<void>();
  @override
  Future<void> prepareForRemoteRemoval() async {
    if (!removalStarted.isCompleted) removalStarted.complete();
    await removalGate?.future;
  }

  Completer<void>? readyGate;
  Object? readyError;
  final waiting = Completer<void>();
  @override
  Future<void> waitUntilRemoteFrameReady() async {
    if (!waiting.isCompleted) waiting.complete();
    await readyGate?.future;
    if (readyError case final error?) throw error;
  }

  @override
  void registerRemoteTrack(
    RealtimeVideoTrack track, {
    required void Function(InteractionFrame frame) interactionListener,
  }) {}
  @override
  void resetRemoteTrack(RealtimeVideoTrack? track) {}
  @override
  void setRemoteStream(RemoteStream? stream) {}
}

final class _FakeSessions implements RealtimeSessionServicing {
  Object? closeError;
  final closedSessions = <String>[];
  RealtimeSessionHeartbeatFailureHandler? _heartbeatFailureHandler;
  final heartbeatStarts = <({String sessionID, int? graceSeconds})>[];
  void Function()? onCreateSession;

  Future<void> failHeartbeat(Object error) async =>
      _heartbeatFailureHandler?.call('session-1', error);

  @override
  Future<void> closeSession({required String sessionID}) async {
    closedSessions.add(sessionID);
    if (closeError case final error?) throw error;
  }

  @override
  Future<RealtimeSession> createSession({
    required RealtimeModel model,
    Future<void>? cancellation,
  }) async {
    onCreateSession?.call();
    return const RealtimeSession(
      id: 'session-1',
      connection: RealtimeSessionConnection(
        roomID: 'room-1',
        userID: 'user-1',
        token: 'token-1',
        botName: 'bot-1',
      ),
    );
  }

  @override
  void startHeartbeat({
    required String sessionID,
    int? firstHeartbeatGraceSeconds,
    required RealtimeSessionHeartbeatFailureHandler onFailure,
  }) {
    heartbeatStarts.add((
      sessionID: sessionID,
      graceSeconds: firstHeartbeatGraceSeconds,
    ));
    _heartbeatFailureHandler = onFailure;
  }

  @override
  void stopHeartbeat() => _heartbeatFailureHandler = null;
}

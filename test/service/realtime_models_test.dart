import 'package:flutter_test/flutter_test.dart';
import 'package:xmax_sdk/xmax_sdk.dart';

void main() {
  test('realtime routing is selected by environment rather than model', () {
    expect(
      XmaxEnvironment.china.realtimeApiBaseURL.toString(),
      'https://cloud.xmax.22duck.cn/open/api/v1',
    );
    expect(
      XmaxEnvironment.global.realtimeApiBaseURL.toString(),
      'https://api.xmax.ai/open/api/v1',
    );
    expect(RealtimeQualityLevel.values.map((level) => level.value), [
      1,
      2,
      3,
      4,
      5,
    ]);
  });
  test('public enum values use the serialized API contract', () {
    expect(RealtimeModel.values.map((model) => model.value), [
      'x2.1',
      'x2.1-flash',
      'x2.2',
      'x2.2-flash',
    ]);
    expect(CameraPosition.front.value, 'front');
    expect(VideoContentMode.fill.value, 'fill');
    expect(RealtimeConnectionState.generating.value, 'Generating');
    expect(RealtimeConnectionState.values.map((state) => state.value), <String>[
      'Idle',
      'Preparing',
      'Ready',
      'Connecting',
      'Connected',
      'Generating',
      'Disconnecting',
    ]);
    expect(RealtimeNetworkQualityLevel.veryBad.value, 'VeryBad');
    expect(XmaxErrorCode.unsafeImage.value, 'UNSAFE_IMAGE');
  });

  test('RealtimeState reason follows the iOS value contract', () {
    const error = XmaxError(
      code: XmaxErrorCode.rtcError,
      message: 'RTC failed',
    );
    final failure = RealtimeReason.failure(error);

    expect(failure, RealtimeReason.failure(error));
    expect(failure.error, error);
    expect(RealtimeReason.normal.error, isNull);
    expect(RealtimeReason.orientationChanged, isNot(RealtimeReason.normal));
    expect(
      RealtimeState(
        connectionState: RealtimeConnectionState.ready,
        reason: failure,
      ),
      isNot(
        const RealtimeState(connectionState: RealtimeConnectionState.ready),
      ),
    );
  });

  for (final (model, id, name, flash) in const [
    // Exercise the deprecated public entry points for existing integrations.
    // ignore: deprecated_member_use_from_same_package
    (RealtimeModel.x2_1, 'x2.1', 'X2.1', false),
    // ignore: deprecated_member_use_from_same_package
    (RealtimeModel.x2_1_flash, 'x2.1-flash', 'X2.1-Flash', true),
    (RealtimeModel.x2_2, 'x2.2', 'X2.2', false),
    (RealtimeModel.x2_2_flash, 'x2.2-flash', 'X2.2-Flash', true),
  ]) {
    test('$name exposes its capture and generation capabilities', () {
      final sizes = flash
          ? const [
              (704, 1280),
              (1280, 704),
              (960, 960),
              (1024, 768),
              (768, 1024),
            ]
          : const [
              (1920, 1080),
              (1080, 1920),
              (1408, 1408),
              (1152, 1536),
              (1536, 1152),
            ];
      final (width, height) = flash ? (704, 1280) : (1080, 1920);
      expect(model.value, id);
      expect(model.displayName, name);
      expect(model.supportedVideoFormats, [
        for (final (width, height) in sizes)
          RealtimeVideoFormat(width: width, height: height, fps: 30),
      ]);
      expect(model.minimumInputPixels, 200000);
      expect(model.maximumInputPixels, flash ? 960 * 960 : 2100000);
      expect(model.inputSizeAlignment, 32);
      expect(model.defaultFrameRate, 30);
      expect(
        model.defaultCameraFormat,
        RealtimeVideoFormat(width: width, height: height, fps: 30),
      );
    });
  }

  test('RealtimeContext normalizes prompt and reference path', () {
    expect(
      RealtimeContext(prompt: '  dress  ', referencePath: '  /image.png  '),
      RealtimeContext(prompt: 'dress', referencePath: '/image.png'),
    );
    expect(
      RealtimeContext(prompt: 'test', referencePath: ' ').referencePath,
      isNull,
    );
  });

  test('RealtimeVideoFormat validates positive even dimensions and fps', () {
    expect(
      const RealtimeVideoFormat(width: 768, height: 1024, fps: 24).validate,
      returnsNormally,
    );

    for (final format in <RealtimeVideoFormat>[
      const RealtimeVideoFormat(width: 0, height: 1024, fps: 24),
      const RealtimeVideoFormat(width: 767, height: 1024, fps: 24),
      const RealtimeVideoFormat(width: 768, height: 1023, fps: 24),
      const RealtimeVideoFormat(width: 768, height: 1024, fps: 0),
    ]) {
      expect(
        format.validate,
        throwsA(
          isA<XmaxError>().having(
            (error) => error.code,
            'code',
            XmaxErrorCode.invalidConfiguration,
          ),
        ),
      );
    }
  });

  test(
    'RealtimeVideoFormat validates bitrates and preserves encoding on resize',
    () {
      const format = RealtimeVideoFormat(
        width: 832,
        height: 1472,
        fps: 30,
        minimumBitrate: 1000,
        maximumBitrate: 3000,
        encoderPreference: RealtimeVideoEncoderPreference.maintainQuality,
      );
      expect(format.validate, returnsNormally);
      expect(
        format.resized(width: 1024, height: 1920),
        const RealtimeVideoFormat(
          width: 1024,
          height: 1920,
          fps: 30,
          minimumBitrate: 1000,
          maximumBitrate: 3000,
          encoderPreference: RealtimeVideoEncoderPreference.maintainQuality,
        ),
      );
      expect(
        format,
        isNot(const RealtimeVideoFormat(width: 832, height: 1472, fps: 30)),
      );

      for (final invalid in <RealtimeVideoFormat>[
        const RealtimeVideoFormat(
          width: 832,
          height: 1472,
          fps: 30,
          minimumBitrate: -1,
        ),
        const RealtimeVideoFormat(
          width: 832,
          height: 1472,
          fps: 30,
          maximumBitrate: 0,
        ),
        const RealtimeVideoFormat(
          width: 832,
          height: 1472,
          fps: 30,
          minimumBitrate: 3001,
          maximumBitrate: 3000,
        ),
      ]) {
        expect(invalid.validate, throwsA(isA<XmaxError>()));
      }
    },
  );
}

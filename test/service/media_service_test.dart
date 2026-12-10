import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xmax_sdk/src/service/media/MediaService.dart';
import 'package:xmax_sdk/xmax_sdk.dart';

void main() {
  for (final model in RealtimeModel.values) {
    final service = MediaService(model: model);
    test('${model.value} camera accepts only exact buckets', () {
      for (final format in model.supportedVideoFormats) {
        final size = Size(format.width.toDouble(), format.height.toDouble());
        expect(
          service.resolveMediaSize(size, source: RealtimeMediaSource.camera),
          size,
        );
      }
      for (final size in const [
        Size(832, 1472),
        Size(1024, 1920),
        Size(1920, 1024),
        Size(1120, 1120),
        Size(1024, 1919.9),
        Size(double.nan, 1920),
      ]) {
        expect(
          () => service.resolveMediaSize(
            size,
            source: RealtimeMediaSource.camera,
          ),
          throwsA(isA<XmaxError>()),
        );
      }
    });
    test('${model.value} separates generation canvas from media size', () {
      for (final (source, standard, flash) in const [
        (Size(300, 500), Size(1080, 1920), Size(704, 1280)),
        (Size(500, 300), Size(1920, 1080), Size(1280, 704)),
        (Size(1200, 1600), Size(1152, 1536), Size(768, 1024)),
        (Size(1280, 720), Size(1920, 1080), Size(1280, 704)),
        (Size(800, 800), Size(1408, 1408), Size(960, 960)),
        (Size(1600, 1200), Size(1536, 1152), Size(1024, 768)),
      ]) {
        expect(
          service.resolveGenerationSize(source),
          model.value.endsWith('-flash') ? flash : standard,
        );
      }
      for (final format in model.supportedVideoFormats) {
        final size = Size(format.width.toDouble(), format.height.toDouble());
        expect(service.resolveGenerationSize(size), size);
      }
      expect(
        () => service.resolveGenerationSize(const Size(0, 300)),
        throwsA(isA<XmaxError>()),
      );
    });
  }
  test('Flash scales external media within its own pixel budget', () {
    final service = MediaService(model: RealtimeModel.x2_2_flash);
    final media = service.resolveMediaSize(
      const Size(1920, 1080),
      source: RealtimeMediaSource.external,
    );
    expect(media, const Size(1280, 720));
    expect(service.resolveGenerationSize(media), const Size(1280, 704));
  });

  test(
    'returned sizes may fall below the input minimum at every quality tier',
    () {
      final service = MediaService();
      for (final baseline in service.model.supportedVideoFormats) {
        final source = Size(
          baseline.width.toDouble(),
          baseline.height.toDouble(),
        );
        final target = service.resolveTargetSize(
          source,
          maximumSize: Size(source.width / 4, source.height / 4),
        );
        expect(target.width, lessThanOrEqualTo(source.width / 4));
        expect(target.height, lessThanOrEqualTo(source.height / 4));
        expect(
          target.width * target.height,
          lessThan(service.model.minimumInputPixels),
        );
        expect(target.width % 4, 0);
        expect(target.height % 4, 0);
        expect(target.width * source.height, target.height * source.width);
      }
    },
  );

  test(
    'X2.1 return sizes preserve each canvas aspect and four-pixel alignment',
    () {
      final service = MediaService();
      for (final (source, expected) in const [
        (Size(1920, 1080), Size(448, 252)),
        (Size(1080, 1920), Size(252, 448)),
        (Size(1408, 1408), Size(352, 352)),
        (Size(1152, 1536), Size(288, 384)),
        (Size(1536, 1152), Size(384, 288)),
      ]) {
        expect(
          service.resolveTargetSize(
            source,
            maximumSize: Size(source.width / 4, source.height / 4),
          ),
          expected,
        );
      }
    },
  );

  test(
    'camera bucket checks reject small, large, fractional and nonfinite inputs',
    () {
      final service = MediaService();
      for (final size in const [
        Size(512, 960),
        Size(2048, 3840),
        Size(1024, 1919.9),
        Size.zero,
        Size(double.infinity, 1920),
        Size(1024, double.nan),
      ]) {
        expect(
          () => service.resolveMediaSize(
            size,
            source: RealtimeMediaSource.camera,
          ),
          throwsA(
            isA<XmaxError>().having(
              (error) => error.code,
              'code',
              XmaxErrorCode.invalidConfiguration,
            ),
          ),
        );
      }
    },
  );
  test('target size keeps the exact aspect and respects fractional bounds', () {
    final service = MediaService();
    expect(
      service.resolveTargetSize(
        const Size(1024, 1920),
        maximumSize: const Size(819.2, 1536),
      ),
      const Size(800, 1500),
    );
    expect(
      service.resolveTargetSize(
        const Size(300, 500),
        maximumSize: const Size(1000, 1000),
      ),
      const Size(300, 500),
    );
    final size = service.resolveTargetSize(
      const Size(1001, 1501),
      maximumSize: const Size(700, 1000),
    );
    expect(size.width % 4, 0);
    expect(size.height % 4, 0);
    expect(size.width, lessThanOrEqualTo(700));
    expect(size.height, lessThanOrEqualTo(1000));
    expect(
      () => service.resolveTargetSize(
        const Size(1024, 1920),
        maximumSize: const Size(1, 1),
      ),
      throwsA(isA<XmaxError>()),
    );
  });
}

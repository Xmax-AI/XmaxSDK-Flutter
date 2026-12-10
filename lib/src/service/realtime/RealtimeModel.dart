//
//  RealtimeModel.dart
//  XmaxSDK
//
//  Author: 翁跃庭 (Yueting Weng)
//  GitHub: https://github.com/Xmax-AI/XmaxSDK-Flutter
//
//  Copyright (c) 2026 XMAX.AI PTE. LTD.
//

import '../../foundation/errors/XmaxError.dart';
import 'RealtimeCameraRatio.dart';
import 'RealtimeVideoFormat.dart';

/// The model canvas for each framing ratio on the standard models.
const _standardSizes = {
  RealtimeCameraRatio.ratio16x9: (1920, 1080),
  RealtimeCameraRatio.ratio9x16: (1080, 1920),
  RealtimeCameraRatio.ratio1x1: (1408, 1408),
  RealtimeCameraRatio.ratio3x4: (1152, 1536),
  RealtimeCameraRatio.ratio4x3: (1536, 1152),
};

/// The model canvas for each framing ratio on the Flash models.
const _flashSizes = {
  RealtimeCameraRatio.ratio9x16: (704, 1280),
  RealtimeCameraRatio.ratio16x9: (1280, 704),
  RealtimeCameraRatio.ratio1x1: (960, 960),
  RealtimeCameraRatio.ratio4x3: (1024, 768),
  RealtimeCameraRatio.ratio3x4: (768, 1024),
};

/// The maximum local frame pixel area for the standard models.
const _standardMaximumInputPixels = 2100000;

/// The maximum local frame pixel area for the Flash models.
const _flashMaximumInputPixels = 960 * 960;

/// A realtime generation model supported by XmaxSDK.
enum RealtimeModel {

  /// The X2.1 realtime generation model.
  @Deprecated(
    'X2.1 will be phased out. Use RealtimeModel.x2_2 for new integrations.',
  )
  // ignore: constant_identifier_names
  x2_1(
    'x2.1',
    'X2.1',
    _standardMaximumInputPixels,
    _standardSizes,
  ),

  /// The X2.1 Flash realtime generation model.
  @Deprecated(
    'X2.1 Flash will be phased out. Use RealtimeModel.x2_2_flash for new integrations.',
  )
  // ignore: constant_identifier_names
  x2_1_flash(
    'x2.1-flash',
    'X2.1-Flash',
    _flashMaximumInputPixels,
    _flashSizes,
  ),

  /// The X2.2 realtime generation model.
  // ignore: constant_identifier_names
  x2_2(
    'x2.2',
    'X2.2',
    _standardMaximumInputPixels,
    _standardSizes,
  ),

  /// The X2.2 Flash realtime generation model.
  // ignore: constant_identifier_names
  x2_2_flash(
    'x2.2-flash',
    'X2.2-Flash',
    _flashMaximumInputPixels,
    _flashSizes,
  );

  /// Defines a model's identifier, display name, and media limits.
  const RealtimeModel(
    this.value,
    this.displayName,
    this.maximumInputPixels,
    this._cameraSizes,
  );

  /// The model identifier sent to the server when creating a session.
  final String value;

  /// The model's display name.
  final String displayName;

  /// The maximum local media area, in pixels; also limits variable generation canvases.
  final int maximumInputPixels;

  /// The fixed camera dimensions and generation canvases keyed by framing ratio.
  final Map<RealtimeCameraRatio, (int, int)> _cameraSizes;

  /// The supported frame dimensions and recommended frame rates.
  ///
  /// Camera dimensions must match an entry exactly. External video retains its media aspect
  /// ratio and uses the closest generation canvas. An empty list allows variable canvas
  /// dimensions, resolved using pixel limits and alignment.
  List<RealtimeVideoFormat> get supportedVideoFormats =>
      List.unmodifiable(_cameraSizes.values.map(_cameraFormat));

  /// The minimum local media and uplink area, in pixels; also limits variable generation canvases.
  int get minimumInputPixels => 200000;

  /// The dimension alignment, in pixels, used to resolve variable generation canvases.
  int get inputSizeAlignment => 32;

  /// The default frame rate when no video format is specified.
  int get defaultFrameRate => 30;

  /// The camera format used when the caller omits both a format and a framing ratio.
  RealtimeVideoFormat get defaultCameraFormat => resolveCameraFormat(
    this,
    RealtimeCameraRatio.ratio9x16,
  );

  /// Builds a camera format for the model's supported [size], in pixels.
  RealtimeVideoFormat _cameraFormat(
    (int, int) size,
  ) => RealtimeVideoFormat(
    width: size.$1,
    height: size.$2,
    fps: defaultFrameRate,
  );
}

/// Resolves a model's output dimensions and default frame rate for a camera framing ratio.
///
/// Parameters:
/// - [model]: The model defining the output dimensions.
/// - [ratio]: The requested framing ratio.
///
/// Throws an invalid configuration error if the model does not support the ratio.
RealtimeVideoFormat resolveCameraFormat(
  RealtimeModel model,
  RealtimeCameraRatio ratio,
) {
  final size = model._cameraSizes[ratio];
  if (size == null) {
    throw XmaxError(
      code: XmaxErrorCode.invalidConfiguration,
      message: 'Model ${model.value} does not support camera ratio ${ratio.name}',
    );
  }

  return model._cameraFormat(size);
}

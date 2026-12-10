//
//  RealtimeCameraRatio.dart
//  XmaxSDK
//
//  Author: 翁跃庭 (Yueting Weng)
//  GitHub: https://github.com/Xmax-AI/XmaxSDK-Flutter
//
//  Copyright (c) 2026 XMAX.AI PTE. LTD.
//

/// A camera framing ratio resolved to the selected model's output dimensions.
///
/// The model's supported dimensions may approximate the requested ratio.
enum RealtimeCameraRatio {

  /// A 16:9 landscape frame.
  ratio16x9,

  /// A 9:16 portrait frame.
  ratio9x16,

  /// A 1:1 square frame.
  ratio1x1,

  /// A 3:4 portrait frame.
  ratio3x4,

  /// A 4:3 landscape frame.
  ratio4x3,
}

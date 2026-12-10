import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:xmax_sdk/xmax_sdk.dart';

import '../../localization/xlab_localization.dart';

String _ratioLabel(RealtimeCameraRatio ratio) => switch (ratio) {
  RealtimeCameraRatio.ratio16x9 => '16:9',
  RealtimeCameraRatio.ratio9x16 => '9:16',
  RealtimeCameraRatio.ratio1x1 => '1:1',
  RealtimeCameraRatio.ratio3x4 => '3:4',
  RealtimeCameraRatio.ratio4x3 => '4:3',
};

VideoContentMode realtimeCameraContentMode(RealtimeCameraRatio ratio) =>
    ratio == RealtimeCameraRatio.ratio9x16
    ? VideoContentMode.fill
    : VideoContentMode.fit;

Future<RealtimeCameraRatio?> showRealtimeCameraFormatMenu({
  required BuildContext context,
  required RealtimeCameraRatio currentRatio,
  required ValueChanged<Route<RealtimeCameraRatio>> onPresented,
}) {
  final route = CupertinoModalPopupRoute<RealtimeCameraRatio>(
    barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
    builder: (context) => CupertinoActionSheet(
      key: const ValueKey('realtime-camera-format-menu'),
      title: Text(XLabLocalization.shared.text('realtime.camera.format')),
      actions: [
        for (final ratio in RealtimeCameraRatio.values)
          CupertinoActionSheetAction(
            key: ValueKey('realtime-camera-format-${ratio.name}'),
            isDefaultAction: ratio == currentRatio,
            onPressed: () => Navigator.of(context).pop(ratio),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(_ratioLabel(ratio)),
                if (ratio == currentRatio) ...[
                  const SizedBox(width: 8),
                  const Icon(Icons.check_rounded, size: 18),
                ],
              ],
            ),
          ),
      ],
      cancelButton: CupertinoActionSheetAction(
        onPressed: () => Navigator.of(context).pop(),
        child: Text(XLabLocalization.shared.text('common.cancel')),
      ),
    ),
  );
  onPresented(route);
  return Navigator.of(context, rootNavigator: true).push(route);
}

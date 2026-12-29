import 'package:material_ui/material_ui.dart';
import 'package:flutter_svg/flutter_svg.dart';

/// An outline icon from `assets/icons/` (IconMCP, MIT licence: https://iconmcp.com).
/// Drawn on a 16-unit grid with a 1.25 px stroke at 24 px; recolored with [AppIcon.color] or the
/// surrounding [IconTheme], like Material's [IconData].
@immutable
class AppIconData {
  const AppIconData(this.asset);
  final String asset;

  @override
  bool operator ==(Object other) => other is AppIconData && other.asset == asset;
  @override
  int get hashCode => asset.hashCode;
}

/// The app's icon set. To add one: fetch the SVG from IconMCP (`get_icon`, default style) into
/// `assets/icons/<name>.svg` and add a constant here.
abstract final class AppIcons {
  static const aiSparkle = AppIconData('assets/icons/ai-sparkle.svg');
  static const alert = AppIconData('assets/icons/alert.svg');
  static const alertCircle = AppIconData('assets/icons/alert-circle.svg');
  static const archive = AppIconData('assets/icons/archive.svg');
  static const arrowDown = AppIconData('assets/icons/arrow-down.svg');
  static const arrowLeft = AppIconData('assets/icons/arrow-left.svg');
  static const arrowRight = AppIconData('assets/icons/arrow-right.svg');
  static const arrowUp = AppIconData('assets/icons/arrow-up.svg');
  static const badgeCheck = AppIconData('assets/icons/badge-check.svg');
  static const batteryCharging = AppIconData('assets/icons/battery-charging.svg');
  static const batteryFull = AppIconData('assets/icons/battery-full.svg');
  static const batteryLow = AppIconData('assets/icons/battery-low.svg');
  static const batteryMedium = AppIconData('assets/icons/battery-medium.svg');
  static const bell = AppIconData('assets/icons/bell.svg');
  static const bellOff = AppIconData('assets/icons/bell-off.svg');
  static const bellRing = AppIconData('assets/icons/bell-ring.svg');
  static const bolt = AppIconData('assets/icons/bolt.svg');
  static const browser = AppIconData('assets/icons/browser.svg');
  static const camera = AppIconData('assets/icons/camera.svg');
  static const caretDown = AppIconData('assets/icons/caret-down.svg');
  static const cast = AppIconData('assets/icons/cast.svg');
  static const check = AppIconData('assets/icons/check.svg');
  static const checkbox = AppIconData('assets/icons/checkbox.svg');
  static const checkboxChecked = AppIconData('assets/icons/checkbox-checked.svg');
  static const chevronDown = AppIconData('assets/icons/chevron-down.svg');
  static const chevronLeft = AppIconData('assets/icons/chevron-left.svg');
  static const chevronRight = AppIconData('assets/icons/chevron-right.svg');
  static const chevronUp = AppIconData('assets/icons/chevron-up.svg');
  static const chevronsUpDown = AppIconData('assets/icons/chevrons-up-down.svg');
  static const circle = AppIconData('assets/icons/circle.svg');
  static const circleCheck = AppIconData('assets/icons/circle-check.svg');
  static const share = AppIconData('assets/icons/share.svg');
  static const clipboardList = AppIconData('assets/icons/clipboard-list.svg');
  static const close = AppIconData('assets/icons/close.svg');
  static const cloudDownload = AppIconData('assets/icons/cloud-download.svg');
  static const cloudUpload = AppIconData('assets/icons/cloud-upload.svg');
  static const code = AppIconData('assets/icons/code.svg');
  static const copy = AppIconData('assets/icons/copy.svg');
  static const cpu = AppIconData('assets/icons/cpu.svg');
  static const cropRatio = AppIconData('assets/icons/crop-ratio.svg');
  static const deleteKey = AppIconData('assets/icons/delete-key.svg');
  static const desktopComputer = AppIconData('assets/icons/desktop-computer.svg');
  static const dot = AppIconData('assets/icons/dot.svg');
  static const edit = AppIconData('assets/icons/edit.svg');
  static const externalLink = AppIconData('assets/icons/external-link.svg');
  static const eye = AppIconData('assets/icons/eye.svg');
  static const file = AppIconData('assets/icons/file.svg');
  static const fileCode = AppIconData('assets/icons/file-code.svg');
  static const filePdf = AppIconData('assets/icons/file-pdf.svg');
  static const fileRename = AppIconData('assets/icons/file-rename.svg');
  static const fileText = AppIconData('assets/icons/file-text.svg');
  static const fileUp = AppIconData('assets/icons/file-up.svg');
  static const folder = AppIconData('assets/icons/folder.svg');
  static const folderCode = AppIconData('assets/icons/folder-code.svg');
  static const folderOpen = AppIconData('assets/icons/folder-open.svg');
  static const gallery = AppIconData('assets/icons/gallery.svg');
  static const gauge = AppIconData('assets/icons/gauge.svg');
  static const gitBranch = AppIconData('assets/icons/git-branch.svg');
  static const gitCheckout = AppIconData('assets/icons/git-checkout.svg');
  static const gitDiff = AppIconData('assets/icons/git-diff.svg');
  static const gitMerge = AppIconData('assets/icons/git-merge.svg');
  static const gitRebase = AppIconData('assets/icons/git-rebase.svg');
  static const globe = AppIconData('assets/icons/globe.svg');
  static const handStop = AppIconData('assets/icons/hand-stop.svg');
  static const hash = AppIconData('assets/icons/hash.svg');
  static const help = AppIconData('assets/icons/help.svg');
  static const history = AppIconData('assets/icons/history.svg');
  static const home = AppIconData('assets/icons/home.svg');
  static const image = AppIconData('assets/icons/image.svg');
  static const imageBroken = AppIconData('assets/icons/image-broken.svg');
  static const info = AppIconData('assets/icons/info.svg');
  static const keyboard = AppIconData('assets/icons/keyboard.svg');
  static const keyboardHide = AppIconData('assets/icons/keyboard-hide.svg');
  static const laptop = AppIconData('assets/icons/laptop.svg');
  static const layers = AppIconData('assets/icons/layers.svg');
  static const linkOff = AppIconData('assets/icons/link-off.svg');
  static const listChecks = AppIconData('assets/icons/list-checks.svg');
  static const lock = AppIconData('assets/icons/lock.svg');
  static const map = AppIconData('assets/icons/map.svg');
  static const maximize = AppIconData('assets/icons/maximize.svg');
  static const message = AppIconData('assets/icons/message.svg');
  static const messagePlus = AppIconData('assets/icons/message-plus.svg');
  static const minimize = AppIconData('assets/icons/minimize.svg');
  static const mobileDev = AppIconData('assets/icons/mobile-dev.svg');
  static const monitor = AppIconData('assets/icons/monitor.svg');
  static const monitorSmartphone = AppIconData('assets/icons/monitor-smartphone.svg');
  static const moreHorizontal = AppIconData('assets/icons/more-horizontal.svg');
  static const moreVertical = AppIconData('assets/icons/more-vertical.svg');
  static const multiAgent = AppIconData('assets/icons/multi-agent.svg');
  static const noteEdit = AppIconData('assets/icons/note-edit.svg');
  static const paste = AppIconData('assets/icons/paste.svg');
  static const play = AppIconData('assets/icons/play.svg');
  static const plug = AppIconData('assets/icons/plug.svg');
  static const plus = AppIconData('assets/icons/plus.svg');
  static const power = AppIconData('assets/icons/power.svg');
  static const puzzlePiece = AppIconData('assets/icons/puzzle-piece.svg');
  static const radioButton = AppIconData('assets/icons/radio-button.svg');
  static const radioButtonChecked = AppIconData('assets/icons/radio-button-checked.svg');
  static const refresh = AppIconData('assets/icons/refresh.svg');
  static const robot = AppIconData('assets/icons/robot.svg');
  static const rollback = AppIconData('assets/icons/rollback.svg');
  static const scanFace = AppIconData('assets/icons/scan-face.svg');
  static const search = AppIconData('assets/icons/search.svg');
  static const send = AppIconData('assets/icons/send.svg');
  static const settings = AppIconData('assets/icons/settings.svg');
  static const shield = AppIconData('assets/icons/shield.svg');
  static const sliders = AppIconData('assets/icons/sliders.svg');
  static const smartphone = AppIconData('assets/icons/smartphone.svg');
  static const smartphoneRotate = AppIconData('assets/icons/smartphone-rotate.svg');
  static const stop = AppIconData('assets/icons/stop.svg');
  static const stopCircle = AppIconData('assets/icons/stop-circle.svg');
  static const sync = AppIconData('assets/icons/sync.svg');
  static const tablet = AppIconData('assets/icons/tablet.svg');
  static const tag = AppIconData('assets/icons/tag.svg');
  static const terminal = AppIconData('assets/icons/terminal.svg');
  static const thermometer = AppIconData('assets/icons/thermometer.svg');
  static const trash = AppIconData('assets/icons/trash.svg');
  static const undo = AppIconData('assets/icons/undo.svg');
  static const video = AppIconData('assets/icons/video.svg');
  static const volume = AppIconData('assets/icons/volume.svg');
  static const volumeMinus = AppIconData('assets/icons/volume-minus.svg');
  static const volumePlus = AppIconData('assets/icons/volume-plus.svg');
  static const volumeOff = AppIconData('assets/icons/volume-off.svg');
  static const wrench = AppIconData('assets/icons/wrench.svg');
}

/// Drop-in for Material's [Icon]: takes size, color and opacity from the [IconTheme] when not given,
/// so it works inside [IconButton], [ListTile], navigation bars and disabled states.
class AppIcon extends StatelessWidget {
  const AppIcon(this.icon, {super.key, this.size, this.color, this.semanticLabel});

  final AppIconData? icon;
  final double? size;
  final Color? color;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final theme = IconTheme.of(context);
    final s = size ?? theme.size ?? 24;
    final icon = this.icon;
    if (icon == null) return SizedBox(width: s, height: s);
    var c = color ?? theme.color ?? const Color(0xFF000000);
    final opacity = theme.opacity;
    if (color == null && opacity != null && opacity != 1) c = c.withValues(alpha: c.a * opacity);
    // Centered in a fixed box like Material's Icon, so a parent that enforces a minimum size
    // (InputDecoration.prefixIcon, ...) pads the icon instead of stretching it.
    return SizedBox(
      width: s,
      height: s,
      child: Center(
        child: SvgPicture.asset(
          icon.asset,
          width: s,
          height: s,
          colorFilter: ColorFilter.mode(c, BlendMode.srcIn),
          semanticsLabel: semanticLabel,
          excludeFromSemantics: semanticLabel == null,
        ),
      ),
    );
  }
}

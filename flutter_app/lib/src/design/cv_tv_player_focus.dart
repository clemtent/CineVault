import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// Parcours TV explicite : les variations pause/direct ne doivent pas isoler ⚙.
class CvTvPlayerFocus {
  static FocusNode timelineOrPlay(FocusNode timeline, FocusNode play) =>
      timeline.context != null && timeline.canRequestFocus ? timeline : play;
  static bool move(
    LogicalKeyboardKey key, {
    required bool paused,
    required FocusNode settings,
    FocusNode? info,
    required FocusNode exit,
    required FocusNode play,
    required FocusNode rewind,
    required FocusNode forward,
    required FocusNode scrub,
    required FocusNode actions,
    required FocusNode restart,
    required FocusNode episodes,
  }) {
    final current = FocusManager.instance.primaryFocus;
    final up = key == LogicalKeyboardKey.arrowUp,
        down = key == LogicalKeyboardKey.arrowDown;
    final left = key == LogicalKeyboardKey.arrowLeft,
        right = key == LogicalKeyboardKey.arrowRight;
    if (!(up || down || left || right)) return false;
    bool available(FocusNode node) =>
        node.context != null && node.canRequestFocus;
    FocusNode? target;
    if (current == settings || current == exit || (info != null && current == info)) {
      target = down
          ? (paused && available(scrub) ? scrub : play)
          : left
          ? (current == settings && info != null && available(info) ? info : exit)
          : right
          ? (current == exit && info != null && available(info) ? info : settings)
          : current;
    } else if (current == play || current == rewind || current == forward) {
      target = up
          ? (paused && available(scrub) ? scrub : settings)
          : down
          ? (paused
                ? (available(restart) ? restart : actions)
                : available(scrub)
                ? scrub
                : actions)
          : left
          ? (current == forward
                ? play
                : available(rewind)
                ? rewind
                : play)
          : (current == rewind
                ? play
                : available(forward)
                ? forward
                : play);
    } else if (current == scrub && (up || down)) {
      target = up
          ? (paused ? settings : play)
          : paused
          ? play
          : actions;
    } else if (current == actions && (up || down)) {
      target = up ? (paused ? play : timelineOrPlay(scrub, play)) : actions;
    } else if (current == restart || current == episodes) {
      target = up
          ? play
          : down
          ? actions
          : left
          ? restart
          : available(episodes)
          ? episodes
          : restart;
    }
    if (target == null) return false;
    if (available(target)) target.requestFocus();
    return true;
  }
}

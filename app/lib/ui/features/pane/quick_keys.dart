import 'dart:async';

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:provider/provider.dart';

import '../../../data/repositories/machine_connection.dart';

import 'package:herdr_mobile/ui/core/kit.dart';

import 'key_modifiers.dart';

const quickKeysHeight = 44.0;

sealed class _Key {
  const _Key(this.label, {this.icon, this.semantic});

  final String label;
  final IconData? icon;
  final String? semantic;
}

/// Presses herdr key combo(s). With [repeat], holding the key repeats it.
final class _Send extends _Key {
  const _Send(super.label, this.keys, {super.icon, super.semantic, this.repeat = false});

  final List<String> keys;
  final bool repeat;
}

/// Types [text] into the composer (the field the keyboard is editing), not
/// into the pane.
final class _Insert extends _Key {
  const _Insert(super.label, this.text, {super.icon, super.semantic});

  final String text;
}

/// Arms Ctrl or Alt for the next key ([StickyModifiers]).
final class _Modifier extends _Key {
  const _Modifier(super.label, {required this.ctrl});

  final bool ctrl;
}

const _up = _Send('', ['up'], icon: LucideIcons.arrowUp, semantic: 'Up', repeat: true);
const _down = _Send('', ['down'], icon: LucideIcons.arrowDown, semantic: 'Down', repeat: true);
const _left = _Send('', ['left'], icon: LucideIcons.arrowLeft, semantic: 'Left', repeat: true);
const _right = _Send('', ['right'], icon: LucideIcons.arrowRight, semantic: 'Right', repeat: true);
const _shiftLeft = _Send('shift+←', ['shift+left'], semantic: 'Shift + Left', repeat: true);

const _agentKeys = <_Key>[
  _shiftLeft,
  _Send('esc', ['esc']),
  _up,
  _down,
  _Send('', ['enter'], icon: LucideIcons.cornerDownLeft, semantic: 'Enter'),
  // Space toggles a checkbox in an agent prompt.
  _Send('', ['space'], icon: LucideIcons.space, semantic: 'Space'),
  _Insert('', '\n', icon: LucideIcons.pilcrow, semantic: 'New line'),
  _Insert('/', '/'),
  _left,
  _right,
  _Insert('@', '@'),
  _Modifier('ctrl', ctrl: true),
  _Modifier('alt', ctrl: false),
  _Send('tab', ['tab']),
  _Send('shift+tab', ['shift+tab']),
  _Send('ctrl+c', ['ctrl+c']),
];

// A shell has no newline key (a pasted line would run) but needs the symbols a
// phone keyboard hides on its second page.
const _shellKeys = <_Key>[
  _shiftLeft,
  _Send('esc', ['esc']),
  _up,
  _down,
  _Send('', ['enter'], icon: LucideIcons.cornerDownLeft, semantic: 'Enter'),
  _left,
  _right,
  _Modifier('ctrl', ctrl: true),
  _Modifier('alt', ctrl: false),
  _Send('tab', ['tab']),
  _Send('ctrl+c', ['ctrl+c']),
  _Send('ctrl+d', ['ctrl+d']),
  _Insert('/', '/'),
  _Insert('~', '~'),
  _Insert('-', '-'),
  _Insert('|', '|'),
];

/// Keys a phone keyboard lacks. Horizontally scrolling. The set follows what
/// the pane runs: an agent gets a new-line key, a shell gets symbols.
///
/// A tap on a key never moves focus, so the keyboard stays up.
class QuickKeys extends StatelessWidget {
  const QuickKeys({
    super.key,
    required this.paneId,
    required this.modifiers,
    required this.onKeys,
    required this.onInsert,
  });

  final String paneId;
  final StickyModifiers modifiers;

  /// Presses [keys] in the pane. A held key waits for the answer before it
  /// repeats, so a slow link never builds a queue of presses.
  final Future<void> Function(List<String> keys) onKeys;
  final ValueChanged<String> onInsert;

  @override
  Widget build(BuildContext context) {
    final (enabled, agent) = context.select<MachineConnection, (bool, bool)>(
      (m) => (m.acceptsInput(paneId), m.paneById(paneId)?.agent != null),
    );
    final set = agent ? _agentKeys : _shellKeys;
    return SizedBox(
      height: quickKeysHeight,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: Gap.lg),
        itemCount: set.length,
        separatorBuilder: (_, _) => const SizedBox(width: Gap.sm),
        itemBuilder: (_, i) => switch (set[i]) {
          final _Send key => _cap(
            key,
            onTap: enabled ? () => unawaited(onKeys(key.keys)) : null,
            onRepeat: enabled && key.repeat ? () => onKeys(key.keys) : null,
          ),
          final _Insert key => _cap(key, onTap: enabled ? () => onInsert(key.text) : null),
          final _Modifier key => ListenableBuilder(
            listenable: modifiers,
            builder: (_, _) => _cap(
              key,
              active: key.ctrl ? modifiers.ctrl : modifiers.alt,
              onTap: !enabled
                  ? null
                  : () {
                      if (key.ctrl) {
                        modifiers.toggleCtrl();
                      } else {
                        modifiers.toggleAlt();
                      }
                    },
            ),
          ),
        },
      ),
    );
  }

  /// Icon and symbol keys have spoken names. Other keys read their text.
  static Widget _cap(_Key key, {required VoidCallback? onTap, Future<void> Function()? onRepeat, bool? active}) =>
      KeyCap(
        label: key.icon == null ? key.label : null,
        icon: key.icon,
        semanticLabel: key.semantic,
        onTap: onTap,
        onRepeat: onRepeat,
        active: active,
      );
}

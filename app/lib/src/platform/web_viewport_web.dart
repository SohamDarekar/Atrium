import 'dart:js_interop';
import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:web/web.dart' as web;

/// Gives Flutter the device's safe-area insets, which Flutter web does not
/// report itself (its `padding` and `viewPadding` are always zero).
///
/// index.html exposes `env(safe-area-inset-*)` as the custom properties
/// `--atrium-inset-top/right/bottom/left` and pads a hidden probe element
/// (`#atrium-insets`) by them; this reads the probe's computed padding, in
/// CSS pixels, which are Flutter's logical pixels. It re-reads on resize,
/// orientation change, visual-viewport resize and whenever the probe's box
/// changes (iOS can report the insets a moment after launch, and again after
/// rotation).
///
/// Also writes [background] into `--atrium-bg`, the page background behind
/// the Flutter view, so a launch or rotation never flashes the wrong theme.
class WebViewport extends StatefulWidget {
  const WebViewport({required this.background, required this.child, super.key});

  final Color background;
  final Widget child;

  @override
  State<WebViewport> createState() => _WebViewportState();
}

class _WebViewportState extends State<WebViewport> {
  static const String _probeId = 'atrium-insets';

  EdgeInsets _insets = EdgeInsets.zero;
  web.HTMLElement? _probe;
  web.ResizeObserver? _observer;
  late final JSFunction _onChange = ((web.Event _) => _read()).toJS;

  @override
  void initState() {
    super.initState();
    _probe = _findOrCreateProbe();
    _read();
    web.window.addEventListener('resize', _onChange);
    web.window.addEventListener('orientationchange', _onChange);
    web.window.visualViewport?.addEventListener('resize', _onChange);
    final web.HTMLElement? probe = _probe;
    if (probe != null) {
      _observer = web.ResizeObserver(
        ((JSArray<web.ResizeObserverEntry> _, web.ResizeObserver __) => _read())
            .toJS,
      )..observe(probe, web.ResizeObserverOptions(box: 'border-box'));
    }
    _applyBackground();
  }

  @override
  void didUpdateWidget(WebViewport oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.background != widget.background) _applyBackground();
  }

  @override
  void dispose() {
    web.window.removeEventListener('resize', _onChange);
    web.window.removeEventListener('orientationchange', _onChange);
    web.window.visualViewport?.removeEventListener('resize', _onChange);
    _observer?.disconnect();
    super.dispose();
  }

  web.HTMLElement? _findOrCreateProbe() {
    final web.Element? found = web.document.getElementById(_probeId);
    if (found != null) return found as web.HTMLElement;
    final web.HTMLElement? body = web.document.body;
    if (body == null) return null;
    // index.html normally has it; recreate the same thing if it does not.
    final web.HTMLDivElement probe = web.HTMLDivElement()
      ..id = _probeId
      ..setAttribute('aria-hidden', 'true');
    probe.style
      ..position = 'fixed'
      ..top = '0'
      ..left = '0'
      ..width = '0'
      ..height = '0'
      ..visibility = 'hidden'
      ..pointerEvents = 'none'
      ..padding = 'var(--atrium-inset-top, env(safe-area-inset-top, 0px)) '
          'var(--atrium-inset-right, env(safe-area-inset-right, 0px)) '
          'var(--atrium-inset-bottom, env(safe-area-inset-bottom, 0px)) '
          'var(--atrium-inset-left, env(safe-area-inset-left, 0px))';
    body.append(probe);
    return probe;
  }

  void _read() {
    final web.HTMLElement? probe = _probe;
    if (probe == null || !mounted) return;
    final web.CSSStyleDeclaration style = web.window.getComputedStyle(probe);
    final EdgeInsets next = EdgeInsets.fromLTRB(
      _px(style.paddingLeft),
      _px(style.paddingTop),
      _px(style.paddingRight),
      _px(style.paddingBottom),
    );
    if (next != _insets) setState(() => _insets = next);
  }

  static double _px(String value) {
    final double? parsed = double.tryParse(value.replaceAll('px', '').trim());
    return parsed == null || parsed.isNaN ? 0 : math.max(0, parsed);
  }

  void _applyBackground() {
    final Color c = widget.background;
    final String hex =
        '#${(c.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}';
    final web.Element? root = web.document.documentElement;
    if (root != null) {
      (root as web.HTMLElement).style.setProperty('--atrium-bg', hex);
    }
  }

  @override
  Widget build(BuildContext context) {
    final MediaQueryData data = MediaQuery.of(context);
    // `padding` is what is left of the insets once the keyboard covers
    // part of the screen, as Flutter computes it on other platforms.
    final EdgeInsets padding = EdgeInsets.fromLTRB(
      _insets.left,
      _insets.top,
      _insets.right,
      math.max(0, _insets.bottom - data.viewInsets.bottom),
    );
    return MediaQuery(
      data: data.copyWith(padding: padding, viewPadding: _insets),
      child: widget.child,
    );
  }
}

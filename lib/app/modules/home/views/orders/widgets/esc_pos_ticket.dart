import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:esc_pos_utils_plus/esc_pos_utils_plus.dart' show gbk_bytes;
import 'package:flutter/material.dart';

/// Renders the subset of ESC/POS emitted by the order ticket builders.
class EscPosTicket extends StatelessWidget {
  EscPosTicket({
    super.key,
    required this.paperWidth,
    required List<int> bytes,
    required this.qrPlaceholder,
  }) : _rows = _TicketParser(bytes, paperWidth).parse();

  final int paperWidth;
  final String qrPlaceholder;
  final List<_PaperRow> _rows;

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: Colors.white,
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: LayoutBuilder(
          builder: (context, viewport) {
            final scale = viewport.maxWidth / paperWidth;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final row in _rows)
                  switch (row) {
                    _TextRow(:final runs, :final height) => SizedBox(
                      height: height * scale,
                      child: Stack(
                        clipBehavior: Clip.hardEdge,
                        children: [
                          for (final run in runs)
                            Positioned(
                              left: run.x * scale,
                              width: run.width * scale,
                              height: run.height * scale,
                              bottom: 0,
                              child: FittedBox(
                                fit: BoxFit.fill,
                                alignment: Alignment.centerLeft,
                                child: Text(
                                  run.text,
                                  textDirection: TextDirection.ltr,
                                  textScaler: TextScaler.noScaling,
                                  maxLines: 1,
                                  style: TextStyle(
                                    inherit: false,
                                    fontFamily: 'monospace',
                                    fontSize: 24,
                                    height: 1.1,
                                    color: Colors.black,
                                    fontWeight: run.bold
                                        ? FontWeight.w700
                                        : FontWeight.w400,
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                    _RasterRow(:final bytes, :final stride, :final height) =>
                      Align(
                        alignment: Alignment.centerLeft,
                        child: CustomPaint(
                          size: Size(stride * 8 * scale, height * scale),
                          painter: _RasterPainter(bytes, stride, height),
                        ),
                      ),
                    _QrRow() => Padding(
                      padding: const EdgeInsets.symmetric(vertical: 10),
                      child: Text(
                        qrPlaceholder,
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          color: Colors.black87,
                          fontSize: 12,
                        ),
                      ),
                    ),
                  },
              ],
            );
          },
        ),
      ),
    );
  }
}

sealed class _PaperRow {
  const _PaperRow();
}

class _TextRow extends _PaperRow {
  const _TextRow(this.runs, this.height);
  final List<_TextRun> runs;
  final double height;
}

class _RasterRow extends _PaperRow {
  const _RasterRow(this.bytes, this.stride, this.height);
  final List<int> bytes;
  final int stride;
  final int height;
}

class _QrRow extends _PaperRow {
  const _QrRow();
}

typedef _TextRun = ({
  String text,
  double x,
  double width,
  double height,
  bool bold,
});

class _TicketParser {
  _TicketParser(this.bytes, this.paperWidth);

  final List<int> bytes;
  final int paperWidth;
  final _rows = <_PaperRow>[];
  final _runs = <_TextRun>[];
  int _index = 0;
  double _x = 0;
  bool _bold = false;
  bool _kanji = false;
  bool _fontB = false;
  int _align = 0;
  int _lineAlign = 0;
  int _widthMultiplier = 1;
  int _heightMultiplier = 1;

  List<_PaperRow> parse() {
    while (_index < bytes.length) {
      final code = _read();
      switch (code) {
        case 0x0A:
          _endLine();
        case 0x0D:
          break;
        case 0x1B:
          _escape();
        case 0x1C:
          _kanji = _read() == 0x26;
        case 0x1D:
          _group();
        default:
          if (code >= 0x20) {
            final start = _index - 1;
            while (_index < bytes.length && bytes[_index] >= 0x20) {
              _index++;
            }
            _text(bytes.sublist(start, _index));
          }
      }
    }
    if (_runs.isNotEmpty) _endLine();
    return _rows;
  }

  int _read() {
    if (_index >= bytes.length) {
      throw const FormatException('Incomplete ESC/POS command');
    }
    return bytes[_index++];
  }

  int _short() {
    final low = _read();
    return low | (_read() << 8);
  }

  List<int> _take(int length) {
    if (_index + length > bytes.length) {
      throw const FormatException('Incomplete ESC/POS command payload');
    }
    final values = bytes.sublist(_index, _index + length);
    _index += length;
    return values;
  }

  void _escape() {
    switch (_read()) {
      case 0x40: // ESC @ initializes the printer at the start of a receipt.
        _runs.clear();
        _x = 0;
        _bold = _fontB = _kanji = false;
        _align = _lineAlign = 0;
        _widthMultiplier = _heightMultiplier = 1;
      case 0x4A: // ESC J advances by dots, not full text lines.
        final dots = _read();
        if (_runs.isNotEmpty) _endLine();
        if (dots > 0) _rows.add(_TextRow(const [], dots.toDouble()));
      case 0x24:
        _x = _short().toDouble();
      case 0x61:
        _align = _read() % 48;
      case 0x45:
        _bold = _read().isOdd;
      case 0x4D:
        _fontB = _read().isOdd;
      case 0x64:
        final count = _read();
        for (var i = 0; i < count; i++) {
          _endLine();
        }
      case 0x74:
      case 0x56:
      case 0x2D:
        _read();
      default:
        throw FormatException('Unsupported ESC/POS escape command 0x${bytes[_index - 1].toRadixString(16)}');
    }
  }

  void _group() {
    switch (_read()) {
      case 0x21:
        final size = _read();
        _widthMultiplier = (size >> 4) + 1;
        _heightMultiplier = (size & 0x0F) + 1;
      case 0x42:
      case 0x56:
        _read();
      case 0x76:
        if (_read() != 0x30 || _read() != 0) {
          throw const FormatException('Unsupported ESC/POS raster mode');
        }
        final stride = _short();
        final height = _short();
        if (stride == 0 || height == 0) return;
        if (_runs.isNotEmpty) _endLine();
        _rows.add(_RasterRow(_take(stride * height), stride, height));
        _x = 0;
      case 0x28:
        if (_read() != 0x6B) {
          throw const FormatException('Unsupported ESC/POS group command');
        }
        final data = _take(_short());
        if (data.length >= 2 && data[1] == 0x51) {
          if (_runs.isNotEmpty) _endLine();
          _rows.add(const _QrRow());
        }
      default:
        throw const FormatException('Unsupported ESC/POS group command');
    }
  }

  void _text(List<int> data) {
    final text = _kanji
        ? gbk_bytes.decode(Uint8List.fromList(data))
        : latin1.decode(data);
    final columns = paperWidth == 384 ? (_fontB ? 42 : 32) : (_fontB ? 64 : 48);
    final cell = paperWidth / columns * _widthMultiplier * (_kanji ? 2 : 1);
    final height = (_fontB ? 22.0 : 26.0) * _heightMultiplier;

    // The generator sends absolute dot positions for every table column.
    // Unpositioned strings that exceed the line width wrap on the printer.
    var start = 0;
    while (start < text.length) {
      final remaining = math.max(1, ((paperWidth - _x) / cell + .0001).floor());
      final end = math.min(start + remaining, text.length);
      final part = text.substring(start, end);
      final width = part.length * cell;
      if (_runs.isEmpty) _lineAlign = _align;
      _runs.add((text: part, x: _x, width: width, height: height, bold: _bold));
      _x += width;
      start = end;
      if (start < text.length) _endLine();
    }
  }

  void _endLine() {
    if (_runs.isEmpty) {
      _rows.add(const _TextRow([], 30));
    } else {
      final height = _runs.fold(
        30.0,
        (height, run) => math.max(height, run.height),
      );
      final first = _runs.first;
      final last = _runs.last;
      final slack = paperWidth - last.x - last.width;
      final offset = first.x != 0 || _runs.length != 1
          ? 0.0
          : switch (_lineAlign) {
              1 => slack / 2,
              2 => slack,
              _ => 0.0,
            };
      _rows.add(
        _TextRow([
          for (final run in _runs)
            (
              text: run.text,
              x: run.x + offset,
              width: run.width,
              height: run.height,
              bold: run.bold,
            ),
        ], height),
      );
      _runs.clear();
    }
    _x = 0;
  }
}

class _RasterPainter extends CustomPainter {
  const _RasterPainter(this.bytes, this.stride, this.height);

  final List<int> bytes;
  final int stride;
  final int height;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.width / (stride * 8), size.height / height);
    final pixels = Path();
    for (var y = 0; y < height; y++) {
      for (var x = 0; x < stride * 8; x++) {
        if ((bytes[y * stride + (x >> 3)] & (0x80 >> (x & 7))) != 0) {
          pixels.addRect(Rect.fromLTWH(x.toDouble(), y.toDouble(), 1, 1));
        }
      }
    }
    canvas.drawPath(pixels, Paint()..color = Colors.black);
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _RasterPainter oldDelegate) =>
      oldDelegate.bytes != bytes;
}

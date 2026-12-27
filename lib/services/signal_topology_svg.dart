import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui';

import 'package:serial/serial.dart';

import '../core/recorded_links.dart';
import '../core/signal_topology.dart';

String signalTopologySvg(Mission mission, List<MissionPacket> packets) {
  final links = recordedLinks(mission, packets);
  const escape = HtmlEscape();
  final nodes = {for (final node in mission.nodes) node.id: node};
  final names = {
    for (final edge in links.keys) ...{edge.from: edge.from, edge.to: edge.to},
    for (final node in nodes.values) node.id: node.name,
    Mission.receiverId: 'Ground Station',
  };
  final layout = links.isEmpty
      ? null
      : layoutChartEdges(names.keys, links.keys, const Size(1100, 380));
  final width = layout?.size.width ?? 600;
  final height = (layout?.size.height ?? 95) + 44;
  final svg = StringBuffer(
    '<svg xmlns="http://www.w3.org/2000/svg" width="$width" height="$height" '
    'viewBox="0 0 $width $height" font-family="sans-serif" fill="#202830">'
    '<metadata>Material Icons by Google, CC BY 4.0 '
    '(https://creativecommons.org/licenses/by/4.0/). Glyphs converted to SVG outlines.</metadata>'
    '<rect width="100%" height="100%" fill="white"/>'
    '<text x="24" y="29" font-size="21">Network topology</text>',
  );
  if (layout == null) {
    svg.write(
      '<text x="24" y="70">No link observations in this recording</text></svg>',
    );
    return svg.toString();
  }

  svg.write(
    '<defs><marker id="arrow" markerWidth="7" markerHeight="7" refX="6" '
    'refY="3.5" orient="auto"><path d="M0 0L7 3.5L0 7Z" fill="#66717b"/>'
    '</marker></defs><g transform="translate(0 44)">',
  );
  for (final entry in layout.charts.entries) {
    final edge = entry.key;
    final chart = entry.value;
    final from = layout.positions[edge.from]!;
    final to = layout.positions[edge.to]!;
    final forward = from.dx <= to.dx;
    final input = Offset(forward ? chart.left : chart.right, chart.center.dy);
    final output = Offset(forward ? chart.right : chart.left, chart.center.dy);
    final obstacles = [
      for (final other in layout.charts.entries)
        if (other.key != edge) other.value.inflate(4),
      for (final node in layout.positions.entries)
        if (node.key != edge.from && node.key != edge.to)
          Rect.fromCenter(center: node.value, width: 70, height: 44),
      chart.deflate(1),
    ];
    final incoming = routeChartSegment(from, input, obstacles);
    final outgoing = routeChartSegment(output, to, obstacles);
    if (outgoing.length >= 2) {
      var remaining = 15.0;
      while (outgoing.length >= 2 && remaining > 0) {
        final previous = outgoing[outgoing.length - 2];
        final direction = outgoing.last - previous;
        final distance = direction.distance;
        if (distance <= remaining) {
          outgoing.removeLast();
          remaining -= distance;
        } else {
          outgoing[outgoing.length - 1] -= direction * (remaining / distance);
          remaining = 0;
        }
      }
    }
    for (final path in [incoming, outgoing]) {
      svg.write(
        '<polyline fill="none" stroke="#66717b" marker-end="url(#arrow)" '
        'points="${path.map((point) => '${point.dx},${point.dy}').join(' ')}"/>',
      );
    }
  }
  for (final entry in layout.positions.entries) {
    final p = entry.value;
    final icon = nodes[entry.key]?.icon;
    svg.write(
      '<circle cx="${p.dx}" cy="${p.dy}" r="14" fill="white" stroke="#66717b"/>'
      '<g transform="translate(${p.dx - 9} ${p.dy + 9}) scale(0.03515625 -0.03515625)" fill="#202830">'
      '${_nodeIcon(icon)}</g>'
      '<text x="${p.dx}" y="${p.dy + 28}" text-anchor="middle" font-size="11">'
      '${escape.convert(names[entry.key]!)}</text>',
    );
  }
  final origin = packets.first.receivedAtMs;
  final duration = math.max(1, packets.last.receivedAtMs - origin);
  for (final entry in layout.charts.entries) {
    final edge = entry.key;
    _writeChart(svg, entry.value, links[edge]!, origin, duration);
  }
  svg.write('</g></svg>');
  return svg.toString();
}

// Outlines from the MaterialIcons font bundled with Flutter (512 units/em).
String _nodeIcon(String? icon) => switch (icon) {
  'rocket' => '<path data-icon="rocket_launch_outlined" d="M128 192C110 192 94 185 83 173C58 148 43 43 43 43C43 43 148 58 173 83C185 94 192 110 192 128C192 163 163 192 128 192ZM143 113C137 107 97 97 97 97C97 97 107 137 113 143C117 147 122 149 128 149C140 149 149 140 149 128C149 122 147 117 143 113ZM372 221C507 356 462 462 462 462C462 462 356 507 221 372L168 382C154 385 139 381 129 371L43 284L149 238L238 149L284 43L370 129C380 139 385 154 382 168L372 221ZM158 281 117 298 159 340 190 334C178 317 167 298 158 281ZM298 117 281 158C298 167 317 178 334 190L340 159L298 117ZM341 251C313 223 269 200 255 193L193 255C199 269 223 313 251 341C351 441 426 426 426 426C426 426 441 351 341 251ZM320 277C343 277 363 297 363 320C363 343 343 363 320 363C297 363 277 343 277 320C277 297 297 277 320 277Z"/>',
  'satellite' => '<path data-icon="satellite_alt_outlined" d="M448 213H491C491 107 405 21 299 21V64C381 64 448 131 448 213ZM299 149V107C358 107 405 154 405 213H363C363 178 334 149 299 149ZM390 499 465 424C482 407 482 380 465 364L397 296C381 279 353 279 337 296L310 322L295 307L322 281C338 264 338 237 322 220L292 190C275 174 248 174 231 190L205 217L190 202L216 175C233 159 233 131 216 115L148 47C132 30 105 30 88 47L12 122C-4 139 -4 166 12 183L80 251C97 267 124 267 141 251L167 224L182 239L156 266C139 282 139 309 156 326L186 356C203 373 230 373 246 356L273 330L288 345L261 371C245 388 245 415 261 432L329 499C346 516 373 516 390 499ZM65 175 43 153 118 77 141 100 65 175ZM111 220 88 198 163 122 186 145 111 220ZM216 326 186 296 262 220 292 250 216 326ZM314 424 292 401 367 326 390 349 314 424ZM359 469 337 447 412 371 435 394 359 469Z"/>',
  _ => '<path data-icon="settings_input_antenna_baseline" d="M256 405C173 405 107 339 107 256H149C149 315 197 363 256 363C315 363 363 315 363 256H405C405 339 339 405 256 405ZM277 207C296 215 309 234 309 256C309 285 285 309 256 309C227 309 203 285 203 256C203 234 216 215 235 207V137L162 64L192 34L256 98L320 34L350 64L277 137V207ZM256 491C127 491 21 385 21 256H64C64 362 150 448 256 448C362 448 448 362 448 256H491C491 385 385 491 256 491Z"/>',
};

void _writeChart(
  StringBuffer svg,
  Rect rect,
  Iterable<LinkSample> samples,
  int origin,
  int duration,
) {
  const rateColor = '#21734c';
  const signalColor = '#1765b1';
  final rateMax = samples
      .fold(1.0, (max, point) => math.max(max, point.rate))
      .ceil();
  final signals = samples.map((sample) => sample.rssi).nonNulls;
  final hasSignal = signals.isNotEmpty;
  final low = hasSignal ? (signals.reduce(math.min) / 10).floor() * 10 : -120;
  final high = hasSignal
      ? math.max(low + 10, (signals.reduce(math.max) / 10).ceil() * 10)
      : -40;
  final width = rect.width;
  final height = rect.height;
  const left = 32.0;
  const top = 28.0;
  final right = width - 32;
  final bottom = height - 21;
  svg.write(
    '<g transform="translate(${rect.left} ${rect.top})" font-size="9">'
    '<rect width="$width" height="$height" rx="5" fill="white" stroke="#aeb7c0"/>'
    '<text x="5" y="17" fill="$rateColor">pkt/s</text>'
    '<text x="${width - 5}" y="17" text-anchor="end" fill="$signalColor">'
    '${hasSignal ? 'dBm' : 'dBm · no data'}</text>',
  );
  for (var tick = 0; tick <= 2; tick++) {
    final fraction = tick / 2;
    final y = bottom - fraction * (bottom - top);
    final x = left + fraction * (right - left);
    svg.write(
      '<path d="M$left $y H$right" stroke="#dce2e7"/>'
      '<text x="${left - 4}" y="${y + 3}" text-anchor="end" fill="$rateColor">${(fraction * rateMax).toStringAsFixed(1)}</text>'
      '<text x="$x" y="${height - 6}" text-anchor="middle">${(fraction * duration / 1000).toStringAsFixed(1)} s</text>',
    );
    if (hasSignal) {
      svg.write(
        '<text x="${right + 4}" y="${y + 3}" fill="$signalColor">${(low + fraction * (high - low)).round()}</text>',
      );
    }
  }
  void series(String color, double? Function(LinkSample) normalized) {
    var previous = false;
    final path = StringBuffer();
    for (final sample in samples) {
      final value = normalized(sample);
      // Replay skips bins without signal measurements, joining observed points.
      if (value == null) continue;
      final x = left + (sample.timeMs - origin) / duration * (right - left);
      final y = bottom - value * (bottom - top);
      path.write(
        '${previous ? 'L' : 'M'}${x.toStringAsFixed(2)} ${y.toStringAsFixed(2)}',
      );
      if (!previous) path.write('h0');
      previous = true;
    }
    svg.write(
      '<path d="$path" fill="none" stroke="$color" stroke-width="1.4" stroke-linecap="round"/>',
    );
  }

  series(rateColor, (sample) => sample.rate / rateMax);
  if (hasSignal) {
    series(
      signalColor,
      (sample) =>
          sample.rssi == null ? null : (sample.rssi! - low) / (high - low),
    );
  }
  svg.write('</g>');
}

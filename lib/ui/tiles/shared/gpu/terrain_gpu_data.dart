import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Offset, Rect;

import 'package:vector_math/vector_math.dart' as vm;

import '../satellite_ground.dart';
import '../../../../core/app_config.dart';

/// Pixel rectangles shared by atlas rasterization and GPU UV conversion.
class TerrainAtlasLayout {
  final int width;
  final int height;
  final List<Rect> bands;

  const TerrainAtlasLayout(this.width, this.height, this.bands);
}

/// Preserves pad pixels beside a smaller column of distant imagery.
TerrainAtlasLayout terrainAtlasLayout(
  List<({int width, int height})> images, {
  required bool hasPad,
}) {
  if (images.isEmpty || images.any((i) => i.width < 1 || i.height < 1)) {
    throw ArgumentError('Atlas images must have positive dimensions.');
  }
  final context = hasPad ? images.sublist(0, images.length - 1) : images;
  final contextWidth = context.fold(0, (w, i) => math.max(w, i.width));
  final contextHeight = context.fold(0, (h, i) => h + i.height);
  if (hasPad && context.isNotEmpty) {
    final pad = images.last;
    final padSize = boundedTerrainAtlasSize(
      pad.width,
      pad.height,
      AppConfig.terrainDetailAtlasMaxPixels - AppConfig.terrainAtlasMaxPixels,
    );
    final widthLimit = math.min(
      4096 - padSize.width,
      AppConfig.terrainDetailAtlasMaxPixels ~/ padSize.height - padSize.width,
    );
    if (widthLimit > 0) {
      final scale = math.min(
        1.0,
        math.min(
          math.sqrt(
            AppConfig.terrainAtlasMaxPixels / (contextWidth * contextHeight),
          ),
          math.min(widthLimit / contextWidth, padSize.height / contextHeight),
        ),
      );
      final bands = <Rect>[];
      var y = 0;
      var width = 0;
      for (final image in context) {
        final w = math.max(1, (image.width * scale).floor());
        final h = math.max(1, (image.height * scale).floor());
        bands.add(Rect.fromLTWH(0, y.toDouble(), w.toDouble(), h.toDouble()));
        width = math.max(width, w);
        y += h;
      }
      bands.add(
        Rect.fromLTWH(
          width.toDouble(),
          0,
          padSize.width.toDouble(),
          padSize.height.toDouble(),
        ),
      );
      return TerrainAtlasLayout(
        width + padSize.width,
        math.max(y, padSize.height),
        bands,
      );
    }
  }
  final width = images.map((i) => i.width).reduce(math.max);
  final height = images.fold(0, (h, i) => h + i.height);
  final output = boundedTerrainAtlasSize(
    width,
    height,
    hasPad
        ? AppConfig.terrainDetailAtlasMaxPixels
        : AppConfig.terrainAtlasMaxPixels,
  );
  var y = 0;
  final bands = <Rect>[];
  for (final image in images) {
    bands.add(
      Rect.fromLTWH(
        0,
        y * output.height / height,
        image.width * output.width / width,
        image.height * output.height / height,
      ),
    );
    y += image.height;
  }
  return TerrainAtlasLayout(output.width, output.height, bands);
}

/// Bounds texture upload area and the largest engine texture dimension.
({int width, int height}) boundedTerrainAtlasSize(
  int width,
  int height,
  int maxPixels,
) {
  if (width < 1 || height < 1 || maxPixels < 1) {
    throw ArgumentError('Invalid atlas bounds.');
  }
  final scale = math.min(
    1.0,
    math.min(
      math.sqrt(maxPixels / (width * height)),
      4096 / math.max(width, height),
    ),
  );
  return (
    width: math.max(1, (width * scale).floor()),
    height: math.max(1, (height * scale).floor()),
  );
}

/// Isolate entry point; inputs contain geometry and dimensions, never images.
TerrainAtlasGpuData terrainAtlasInBackground(List<TerrainAtlasTier> tiers) =>
    buildTerrainAtlasGpuData(
      tiers: tiers,
      sunDir: vm.Vector3(0.45, 0.78, 0.30).normalized(),
      layout: terrainAtlasLayout([
        for (final tier in tiers)
          (width: tier.imageWidth, height: tier.imageHeight),
      ], hasPad: tiers.last.isPad),
    );

/// Pure CPU conversion of one retained [TerrainMesh] tier into GPU-ready
/// vertex streams for the satellite drape.
///
/// The retained mesh already carries world positions, surface normals and a
/// baked rim-feather alpha; this adds normalized texture coordinates (the
/// legacy mesh stored them in image pixels) and a baked directional hillshade
/// in the vertex RGB, so the GPU material samples the imagery once and needs
/// no per-frame lighting. Engine-free for unit testing.
class TerrainGpuData {
  final Float32List positions;
  final Float32List normals;
  final Float32List texCoords;
  final Float32List colors;
  final List<int> indices;

  const TerrainGpuData({
    required this.positions,
    required this.normals,
    required this.texCoords,
    required this.colors,
    required this.indices,
  });

  int get vertexCount => positions.length ~/ 3;
}

/// Builds [TerrainGpuData] for [mesh] against an imagery texture of
/// [imageWidth] x [imageHeight] pixels.
///
/// [sunDir] is the world-space (X east, Y up, Z south) unit light direction;
/// [yOffset] nudges a tier a few centimetres above the one it overdraws so the
/// blended tiers never z-fight, and [indexLimit] truncates the index list when
/// a caller renders a lower-detail pass. [uvScale]/[uvOffset] remap the
/// normalized UVs into a sub-region of the texture (the atlas bands).
///
/// Winding: the retained mesh's top side is wound clockwise seen from above,
/// which the engine's backface culling keeps hidden — every triangle is
/// emitted reversed so the drape renders its top side from above and culls
/// from below (cameras are terrain-clamped).
TerrainGpuData buildTerrainGpuData({
  required TerrainMesh mesh,
  required int imageWidth,
  required int imageHeight,
  required vm.Vector3 sunDir,
  double yOffset = 0,
  int? indexLimit,
  Offset uvScale = const Offset(1, 1),
  Offset uvOffset = Offset.zero,
}) {
  final count = mesh.vertexCount;
  final positions = Float32List(count * 3);
  final normals = Float32List(count * 3);
  final texCoords = Float32List(count * 2);
  final colors = Float32List(count * 4);
  final invW = imageWidth <= 0 ? 1.0 : 1.0 / imageWidth;
  final invH = imageHeight <= 0 ? 1.0 : 1.0 / imageHeight;
  for (var v = 0; v < count; v++) {
    positions[v * 3] = mesh.world[v * 3];
    positions[v * 3 + 1] = mesh.world[v * 3 + 1] + yOffset;
    positions[v * 3 + 2] = mesh.world[v * 3 + 2];
    final nx = mesh.normals[v * 3];
    final ny = mesh.normals[v * 3 + 1];
    final nz = mesh.normals[v * 3 + 2];
    normals[v * 3] = nx;
    normals[v * 3 + 1] = ny;
    normals[v * 3 + 2] = nz;
    final uv = mesh.uvPts[v];
    texCoords[v * 2] = uv.dx * invW * uvScale.dx + uvOffset.dx;
    texCoords[v * 2 + 1] = uv.dy * invH * uvScale.dy + uvOffset.dy;
    final lit = nx * sunDir.x + ny * sunDir.y + nz * sunDir.z;
    final shade = 0.72 + 0.28 * (lit > 0 ? lit : 0.0);
    colors[v * 4] = shade;
    colors[v * 4 + 1] = shade;
    colors[v * 4 + 2] = shade;
    colors[v * 4 + 3] = mesh.alpha[v];
  }
  final source = indexLimit == null
      ? mesh.indices
      : mesh.indices.sublist(0, indexLimit.clamp(0, mesh.indices.length));
  final indices = List<int>.filled(source.length, 0);
  for (var i = 0; i + 2 < source.length; i += 3) {
    indices[i] = source[i];
    indices[i + 1] = source[i + 2];
    indices[i + 2] = source[i + 1];
  }
  return TerrainGpuData(
    positions: positions,
    normals: normals,
    texCoords: texCoords,
    colors: colors,
    indices: indices,
  );
}

/// Atlas tiers share the DEM surface and blend in index order.
const double padTierLift = 0.0;
const double midTierLift = 0.0;
const double outerTierLift = 0.0;

/// One drape tier of an atlas: the retained mesh, the pixel size of the
/// imagery it drapes, and the tier's Y lift.
class TerrainAtlasTier {
  final TerrainMesh mesh;
  final int imageWidth;
  final int imageHeight;
  final double yOffset;
  final bool isPad;
  final double opaqueRadius;

  const TerrainAtlasTier({
    required this.mesh,
    required this.imageWidth,
    required this.imageHeight,
    required this.yOffset,
    this.isPad = false,
    this.opaqueRadius = 0,
  });
}

/// Combined GPU vertex streams for drape tiers sharing one atlas texture
/// ([atlasWidth] x [atlasHeight] pixels).
class TerrainAtlasGpuData {
  final Float32List positions;
  final Float32List normals;
  final Float32List texCoords;
  final Float32List colors;
  final List<int> indices;
  final int atlasWidth;
  final int atlasHeight;

  const TerrainAtlasGpuData({
    required this.positions,
    required this.normals,
    required this.texCoords,
    required this.colors,
    required this.indices,
    required this.atlasWidth,
    required this.atlasHeight,
  });

  int get vertexCount => positions.length ~/ 3;
}

/// Builds one combined mesh over [tiers], each tier's UVs remapped into its
/// atlas rectangle and its indices shifted past the tiers before
/// it. The engine blends translucent surfaces per draw call, so one mesh
/// makes the layered blend order the list order — outer context first, sharp
/// pad last — deterministically, instead of leaving it to the engine's
/// translucent depth sort (whose key barely separates tiers whose bounds
/// centers nearly coincide).
TerrainAtlasGpuData buildTerrainAtlasGpuData({
  required List<TerrainAtlasTier> tiers,
  required vm.Vector3 sunDir,
  TerrainAtlasLayout? layout,
}) {
  assert(tiers.isNotEmpty);
  final atlasWidth =
      layout?.width ?? tiers.map((t) => t.imageWidth).reduce(math.max);
  final atlasHeight =
      layout?.height ?? tiers.fold<int>(0, (sum, t) => sum + t.imageHeight);

  final parts = <TerrainGpuData>[];
  var bandY = 0;
  for (var i = 0; i < tiers.length; i++) {
    final tier = tiers[i];
    final band =
        layout?.bands[i] ??
        Rect.fromLTWH(
          0,
          bandY.toDouble(),
          tier.imageWidth.toDouble(),
          tier.imageHeight.toDouble(),
        );
    parts.add(
      buildTerrainGpuData(
        mesh: tier.mesh,
        imageWidth: tier.imageWidth,
        imageHeight: tier.imageHeight,
        sunDir: sunDir,
        yOffset: tier.yOffset,
        uvScale: Offset(band.width / atlasWidth, band.height / atlasHeight),
        uvOffset: Offset(band.left / atlasWidth, band.top / atlasHeight),
      ),
    );
    bandY += tier.imageHeight;
  }

  final vertexCount = parts.fold(0, (sum, p) => sum + p.vertexCount);
  // Fine imagery owns its opaque core. Coarse triangles intersecting the
  // transition remain as backing for the fine tier's radial feather.
  final tierIndices = [
    for (var i = 0; i < parts.length; i++)
      _withoutCoveredTriangles(
        parts[i],
        tiers
            .skip(i + 1)
            .fold(0.0, (radius, tier) => math.max(radius, tier.opaqueRadius)),
      ),
  ];
  final indexCount = tierIndices.fold(
    0,
    (sum, indices) => sum + indices.length,
  );
  final positions = Float32List(vertexCount * 3);
  final normals = Float32List(vertexCount * 3);
  final texCoords = Float32List(vertexCount * 2);
  final colors = Float32List(vertexCount * 4);
  final indices = List<int>.filled(indexCount, 0);

  var vertexFill = 0;
  var indexFill = 0;
  for (final (tierIndex, part) in parts.indexed) {
    final retained = tierIndices[tierIndex];
    final n = part.vertexCount;
    positions.setRange(vertexFill * 3, (vertexFill + n) * 3, part.positions);
    normals.setRange(vertexFill * 3, (vertexFill + n) * 3, part.normals);
    texCoords.setRange(vertexFill * 2, (vertexFill + n) * 2, part.texCoords);
    colors.setRange(vertexFill * 4, (vertexFill + n) * 4, part.colors);
    for (var i = 0; i < retained.length; i++) {
      indices[indexFill + i] = retained[i] + vertexFill;
    }
    vertexFill += n;
    indexFill += retained.length;
  }

  return TerrainAtlasGpuData(
    positions: positions,
    normals: normals,
    texCoords: texCoords,
    colors: colors,
    indices: indices,
    atlasWidth: atlasWidth,
    atlasHeight: atlasHeight,
  );
}

List<int> _withoutCoveredTriangles(TerrainGpuData tier, double radius) {
  if (radius <= 0) return tier.indices;
  final radiusSquared = radius * radius;
  bool covered(int vertex) {
    final x = tier.positions[vertex * 3];
    final z = tier.positions[vertex * 3 + 2];
    return x * x + z * z < radiusSquared;
  }

  final retained = <int>[];
  for (var i = 0; i + 2 < tier.indices.length; i += 3) {
    final a = tier.indices[i];
    final b = tier.indices[i + 1];
    final c = tier.indices[i + 2];
    if (covered(a) && covered(b) && covered(c)) continue;
    retained.addAll([a, b, c]);
  }
  return retained;
}

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../models/wikimedia_image.dart';
import '../services/wikimedia_image_service.dart';
import '../theme/hud_palette.dart';

/// A Commons image card that keeps the source, author, and license visible
/// instead of treating a freely licensed file as an unattributed decoration.
class WikimediaImageSection extends StatefulWidget {
  const WikimediaImageSection({
    super.key,
    required this.service,
    required this.fileName,
    required this.hue,
  });

  final WikimediaImageService service;
  final String? fileName;
  final Color hue;

  @override
  State<WikimediaImageSection> createState() => _WikimediaImageSectionState();
}

class _WikimediaImageSectionState extends State<WikimediaImageSection> {
  late Future<WikimediaImage?> _future;

  @override
  void initState() {
    super.initState();
    _future = widget.service.imageFor(widget.fileName);
  }

  Future<void> _open(Uri url) async {
    await launchUrl(url, mode: LaunchMode.externalApplication);
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<WikimediaImage?>(
      future: _future,
      builder: (context, snapshot) {
        final image = snapshot.data;
        if (image == null) return const SizedBox.shrink();
        return _ImageCard(image: image, hue: widget.hue, onOpen: _open);
      },
    );
  }
}

class _ImageCard extends StatelessWidget {
  const _ImageCard({
    required this.image,
    required this.hue,
    required this.onOpen,
  });

  final WikimediaImage image;
  final Color hue;
  final Future<void> Function(Uri) onOpen;

  @override
  Widget build(BuildContext context) {
    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: hue.withValues(alpha: 0.32)),
        boxShadow: [
          BoxShadow(color: hue.withValues(alpha: 0.12), blurRadius: 26),
        ],
        color: HudPalette.deepField.withValues(alpha: 0.76),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AspectRatio(
            aspectRatio: 1.55,
            child: image.localPath != null
                ? Image.file(
                    File(image.localPath!),
                    fit: BoxFit.cover,
                    errorBuilder: (_, _, _) => Center(
                      child: Text('IMAGE UNAVAILABLE', style: HudPalette.telemetry),
                    ),
                  )
                : Image.network(
              image.imageUrl.toString(),
              headers: WikimediaImageService.mediaHeaders,
              fit: BoxFit.cover,
              errorBuilder: (_, _, _) => Center(
                child: Text('IMAGE UNAVAILABLE', style: HudPalette.telemetry),
              ),
              loadingBuilder: (context, child, progress) => progress == null
                  ? child
                  : Center(
                      child: CircularProgressIndicator(
                        strokeWidth: 1,
                        color: hue.withValues(alpha: 0.7),
                      ),
                    ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'VISUAL SIGNAL',
                  style: HudPalette.telemetry.copyWith(
                    color: hue,
                    letterSpacing: 2.1,
                  ),
                ),
                const SizedBox(height: 7),
                Text(
                  image.attribution,
                  style: HudPalette.relation.copyWith(
                    color: HudPalette.ice.withValues(alpha: 0.78),
                    height: 1.45,
                  ),
                ),
                if (image.description != null) ...[
                  const SizedBox(height: 6),
                  Text(
                    image.description!,
                    style: HudPalette.relation.copyWith(
                      color: HudPalette.ice.withValues(alpha: 0.62),
                      height: 1.4,
                    ),
                  ),
                ],
                const SizedBox(height: 7),
                Wrap(
                  spacing: 12,
                  runSpacing: 5,
                  children: [
                    _SourceLink(
                      label: 'COMMONS FILE',
                      hue: hue,
                      onTap: () => onOpen(image.filePageUrl),
                    ),
                    if (image.licenseUrl != null)
                      _SourceLink(
                        label: 'LICENSE',
                        hue: hue,
                        onTap: () => onOpen(image.licenseUrl!),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _SourceLink extends StatelessWidget {
  const _SourceLink({
    required this.label,
    required this.hue,
    required this.onTap,
  });

  final String label;
  final Color hue;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => GestureDetector(
    onTap: onTap,
    child: Text(
      label,
      style: HudPalette.telemetry.copyWith(
        color: hue,
        decoration: TextDecoration.underline,
        decorationColor: hue.withValues(alpha: 0.5),
      ),
    ),
  );
}

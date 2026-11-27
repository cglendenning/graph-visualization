import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../models/wikidata_node.dart';
import '../models/wikidata_profile.dart';
import '../models/wikimedia_image.dart';
import '../models/wikimedia_media.dart';
import '../models/wikipedia_extract.dart';
import '../services/wikidata_service.dart';
import '../services/wikimedia_image_service.dart';
import '../services/wikipedia_service.dart';
import '../theme/hud_palette.dart';
import '../widgets/media_player_cards.dart';
import '../widgets/node_circle.dart';
import 'about_screen.dart';

/// Multi-modal editorial reader for the central node.
///
/// Reads like a feature article — masthead, hero photography, inline audio &
/// video clips from Wikimedia Commons, interleaved Wikipedia narrative
/// sections, a compact Wikidata fact dossier, and live graph links.
///
/// Pops `String?` when the reader taps one of the connected nodes to jump
/// directly to it on the graph.
class NodeDetailScreen extends StatefulWidget {
  const NodeDetailScreen({
    super.key,
    required this.node,
    required this.degree,
    required this.neighbors,
    required this.wikidataService,
    required this.wikipediaService,
    required this.wikimediaImageService,
  });

  final WikidataNode node;
  final int degree;
  final List<WikidataNeighbor> neighbors;
  final WikidataService wikidataService;
  final WikipediaService wikipediaService;
  final WikimediaImageService wikimediaImageService;

  static Route<String?> route({
    required WikidataNode node,
    required int degree,
    required List<WikidataNeighbor> neighbors,
    required WikidataService wikidataService,
    required WikipediaService wikipediaService,
    required WikimediaImageService wikimediaImageService,
  }) => CupertinoPageRoute<String?>(
    builder: (_) => NodeDetailScreen(
      node: node,
      degree: degree,
      neighbors: neighbors,
      wikidataService: wikidataService,
      wikipediaService: wikipediaService,
      wikimediaImageService: wikimediaImageService,
    ),
  );

  @override
  State<NodeDetailScreen> createState() => _NodeDetailScreenState();
}

class _NodeDetailScreenState extends State<NodeDetailScreen> {
  WikipediaArticle? _article;
  String? _articleError;
  bool _articleLoading = true;

  ArticleMediaBundle _media = ArticleMediaBundle.empty;
  bool _mediaLoading = true;

  late Future<WikidataProfile> _profileFuture;

  @override
  void initState() {
    super.initState();
    _profileFuture = widget.wikidataService.profileFor(widget.node.qid);
    _loadEditorialContent();
  }

  Future<void> _loadEditorialContent() async {
    setState(() {
      _articleLoading = true;
      _articleError = null;
      _mediaLoading = true;
    });

    final articleFuture = widget.wikipediaService.articleFor(
      widget.node.wikipediaTitle,
    );
    final mediaFuture = widget.wikimediaImageService.mediaBundleFor(
      articleTitle: widget.node.wikipediaTitle,
      preferredHeroFileName: widget.node.imageFileName,
    );

    WikipediaArticle? loadedArticle;
    try {
      loadedArticle = await articleFuture;
      if (mounted) {
        setState(() {
          _article = loadedArticle;
          _articleLoading = false;
        });
      }
    } on Object catch (error) {
      if (mounted) {
        setState(() {
          _articleLoading = false;
          _articleError = error is WikipediaUnavailable
              ? error.message
              : 'Could not load the Wikipedia article.';
        });
      }
    }

    try {
      var bundle = await mediaFuture;
      // If Wikipedia redirected to a canonical title with richer media or a
      // lead pageimage that the initial title missed, fetch once more.
      final canonicalTitle = loadedArticle?.title;
      final pageImage = loadedArticle?.leadImageFileName;
      if (bundle.isEmpty &&
          ((canonicalTitle != null &&
                  canonicalTitle != widget.node.wikipediaTitle) ||
              pageImage != null)) {
        bundle = await widget.wikimediaImageService.mediaBundleFor(
          articleTitle: canonicalTitle ?? widget.node.wikipediaTitle,
          preferredHeroFileName: widget.node.imageFileName,
          fallbackPageImageFileName: pageImage,
        );
      } else if (bundle.heroImage == null && pageImage != null) {
        final fallbackHero = await widget.wikimediaImageService.imageFor(
          pageImage,
        );
        if (fallbackHero != null) {
          bundle = ArticleMediaBundle(
            heroImage: fallbackHero,
            galleryImages: bundle.galleryImages,
            audioClips: bundle.audioClips,
            videoClips: bundle.videoClips,
          );
        }
      }

      if (mounted) {
        setState(() {
          _media = bundle;
          _mediaLoading = false;
        });
      }
    } on Object {
      if (mounted) {
        setState(() => _mediaLoading = false);
      }
    }
  }

  Future<void> _openUrl(Uri url) async {
    final opened = await launchUrl(url, mode: LaunchMode.externalApplication);
    if (!opened && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          backgroundColor: HudPalette.deepField,
          content: Text(
            'Could not open $url',
            style: HudPalette.telemetry.copyWith(color: HudPalette.ice),
          ),
        ),
      );
    }
  }

  String _formatDeck(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    return '${trimmed[0].toUpperCase()}${trimmed.substring(1)}';
  }

  @override
  Widget build(BuildContext context) {
    final node = widget.node;
    final hue = node.category.color;
    final deck = _formatDeck(node.description);

    return Scaffold(
      backgroundColor: HudPalette.voidBlack,
      body: DecoratedBox(
        decoration: BoxDecoration(gradient: HudPalette.field(hue)),
        child: SafeArea(
          child: Column(
            children: [
              _TopNavBar(
                node: node,
                onClose: () => Navigator.of(context).pop(),
              ),
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(22, 6, 22, 48),
                  children: [
                    _Masthead(
                      node: node,
                      degree: widget.degree,
                      deck: deck,
                      article: _article,
                      media: _media,
                      hue: hue,
                    ),
                    const SizedBox(height: 20),
                    _HeroSlot(
                      heroImage: _media.heroImage,
                      loading: _mediaLoading,
                      hue: hue,
                    ),
                    if (_media.audioClips.isNotEmpty) ...[
                      const SizedBox(height: 18),
                      InlineAudioCard(clip: _media.audioClips.first, hue: hue),
                    ],
                    const SizedBox(height: 24),
                    _EditorialBody(
                      article: _article,
                      loading: _articleLoading,
                      error: _articleError,
                      media: _media,
                      hue: hue,
                      onRetry: _loadEditorialContent,
                      onOpenUrl: _openUrl,
                    ),
                    const SizedBox(height: 28),
                    _Rule(hue: hue),
                    const SizedBox(height: 24),
                    _FactDossierSection(
                      future: _profileFuture,
                      hue: hue,
                      onOpenUrl: _openUrl,
                    ),
                    const SizedBox(height: 28),
                    _Rule(hue: hue),
                    const SizedBox(height: 24),
                    _ConnectedNodesSection(
                      neighbors: widget.neighbors,
                      hue: hue,
                      onSelectNeighbor: (qid) => Navigator.of(context).pop(qid),
                    ),
                    const SizedBox(height: 22),
                    _Rule(hue: hue),
                    const SizedBox(height: 18),
                    Center(
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () =>
                            Navigator.of(context).push(AboutScreen.route()),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 6),
                          child: Text(
                            'SOURCES & LICENCES',
                            style: HudPalette.telemetry.copyWith(
                              letterSpacing: 2.2,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _TopNavBar extends StatelessWidget {
  const _TopNavBar({required this.node, required this.onClose});

  final WikidataNode node;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final hue = node.category.color;
    return SizedBox(
      height: 46,
      child: Row(
        children: [
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onClose,
            child: const Padding(
              padding: EdgeInsets.symmetric(horizontal: 16),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    CupertinoIcons.chevron_left,
                    size: 16,
                    color: HudPalette.aquaDim,
                  ),
                  SizedBox(width: 5),
                  Text('GRAPH', style: HudPalette.telemetry),
                ],
              ),
            ),
          ),
          const Spacer(),
          Padding(
            padding: const EdgeInsets.only(right: 16),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(999),
                border: Border.all(color: hue.withValues(alpha: 0.28)),
                color: hue.withValues(alpha: 0.07),
              ),
              child: Text(
                '${node.category.label} · ${node.qid}',
                style: HudPalette.telemetry.copyWith(fontSize: 9, color: hue),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _Masthead extends StatelessWidget {
  const _Masthead({
    required this.node,
    required this.degree,
    required this.deck,
    required this.article,
    required this.media,
    required this.hue,
  });

  final WikidataNode node;
  final int degree;
  final String deck;
  final WikipediaArticle? article;
  final ArticleMediaBundle media;
  final Color hue;

  @override
  Widget build(BuildContext context) {
    final photoCount =
        (media.heroImage == null ? 0 : 1) + media.galleryImages.length;
    final metaParts = <String>[
      if (article != null) '${article!.estimatedReadingMinutes} MIN READ',
      'DEG ${degree.toString().padLeft(2, '0')}',
      if (photoCount > 0) '$photoCount ${photoCount == 1 ? 'PHOTO' : 'PHOTOS'}',
      if (media.hasAudio) 'AUDIO',
      if (media.hasVideo) 'VIDEO',
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          metaParts.join('  ·  '),
          style: HudPalette.telemetry.copyWith(
            color: hue.withValues(alpha: 0.85),
            letterSpacing: 1.8,
          ),
        ),
        const SizedBox(height: 10),
        Text(
          node.label,
          style: HudPalette.nodeName.copyWith(
            fontSize: 30,
            height: 1.12,
            letterSpacing: -0.5,
            fontWeight: FontWeight.w700,
          ),
        ),
        if (deck.isNotEmpty) ...[
          const SizedBox(height: 10),
          Text(
            deck,
            style: TextStyle(
              fontSize: 16.5,
              height: 1.45,
              color: HudPalette.ice.withValues(alpha: 0.78),
              fontWeight: FontWeight.w400,
            ),
          ),
        ],
      ],
    );
  }
}

class _HeroSlot extends StatelessWidget {
  const _HeroSlot({
    required this.heroImage,
    required this.loading,
    required this.hue,
  });

  final WikimediaImage? heroImage;
  final bool loading;
  final Color hue;

  @override
  Widget build(BuildContext context) {
    if (heroImage != null) {
      return EditorialPhotoCard(image: heroImage!, hue: hue, isHero: true);
    }
    if (loading) {
      return AspectRatio(
        aspectRatio: 16 / 10,
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(18),
            color: HudPalette.deepField.withValues(alpha: 0.55),
            border: Border.all(color: hue.withValues(alpha: 0.14)),
          ),
          alignment: Alignment.center,
          child: Text(
            'LOADING VISUAL ARCHIVE',
            style: HudPalette.telemetry.copyWith(
              color: hue.withValues(alpha: 0.65),
            ),
          ),
        ),
      );
    }
    // No Commons photo available — fall back to a refined centered node crest.
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Center(
        child: NodeCircle(radius: 42, hue: hue, frosted: true),
      ),
    );
  }
}

class _EditorialBody extends StatelessWidget {
  const _EditorialBody({
    required this.article,
    required this.loading,
    required this.error,
    required this.media,
    required this.hue,
    required this.onRetry,
    required this.onOpenUrl,
  });

  final WikipediaArticle? article;
  final bool loading;
  final String? error;
  final ArticleMediaBundle media;
  final Color hue;
  final VoidCallback onRetry;
  final Future<void> Function(Uri) onOpenUrl;

  @override
  Widget build(BuildContext context) {
    if (loading) {
      return const _ArticleSkeleton();
    }
    if (error != null || article == null) {
      return _ArticleFailure(
        message: error ?? 'Could not load article text.',
        hue: hue,
        onRetry: onRetry,
      );
    }

    final story = article!;
    final inlinePhotos = <WikimediaImage>[];
    final overflowPhotos = <WikimediaImage>[];
    // Interleave up to 2 photos naturally between story sections; put the
    // remainder into a sleek horizontal Photo Archive strip.
    final maxInline = story.sections.length.clamp(0, 2);
    for (var i = 0; i < media.galleryImages.length; i++) {
      if (i < maxInline) {
        inlinePhotos.add(media.galleryImages[i]);
      } else {
        overflowPhotos.add(media.galleryImages[i]);
      }
    }

    final extraAudio = media.audioClips.length > 1
        ? media.audioClips.skip(1).toList(growable: false)
        : const <WikimediaMediaClip>[];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Lead story paragraphs with an editorial left accent bar.
        Container(
          padding: const EdgeInsets.only(left: 14),
          decoration: BoxDecoration(
            border: Border(
              left: BorderSide(color: hue.withValues(alpha: 0.55), width: 2),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (var i = 0; i < story.leadParagraphs.length; i++) ...[
                Text(
                  story.leadParagraphs[i],
                  style: TextStyle(
                    fontSize: i == 0 ? 16.5 : 15.5,
                    height: 1.68,
                    color: i == 0
                        ? const Color(0xFFE4EEF5)
                        : const Color(0xFFC5D5E0),
                  ),
                ),
                if (i != story.leadParagraphs.length - 1)
                  const SizedBox(height: 14),
              ],
            ],
          ),
        ),

        // Primary archival video right after the lead, when available.
        if (media.videoClips.isNotEmpty) ...[
          const SizedBox(height: 22),
          InlineVideoCard(clip: media.videoClips.first, hue: hue),
        ],

        // Narrative sections interleaved with inline photography.
        for (var i = 0; i < story.sections.length; i++) ...[
          const SizedBox(height: 26),
          _SectionHeading(title: story.sections[i].heading, hue: hue),
          const SizedBox(height: 12),
          for (var p = 0; p < story.sections[i].paragraphs.length; p++) ...[
            Text(
              story.sections[i].paragraphs[p],
              style: const TextStyle(
                fontSize: 15.5,
                height: 1.68,
                color: Color(0xFFC2D2DD),
              ),
            ),
            if (p != story.sections[i].paragraphs.length - 1)
              const SizedBox(height: 13),
          ],
          if (i < inlinePhotos.length) ...[
            const SizedBox(height: 20),
            EditorialPhotoCard(image: inlinePhotos[i], hue: hue),
          ],
        ],

        // Secondary video clip if present.
        if (media.videoClips.length > 1) ...[
          const SizedBox(height: 22),
          InlineVideoCard(clip: media.videoClips[1], hue: hue),
        ],

        // Additional audio clips if present.
        for (final clip in extraAudio) ...[
          const SizedBox(height: 16),
          InlineAudioCard(clip: clip, hue: hue),
        ],

        // Remaining photos in a horizontal Photo Archive strip.
        if (overflowPhotos.isNotEmpty) ...[
          const SizedBox(height: 26),
          PhotoGalleryStrip(images: overflowPhotos, hue: hue),
        ],

        // CC BY-SA 4.0 attribution + link to full article on Wikipedia.
        const SizedBox(height: 24),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            color: HudPalette.deepField.withValues(alpha: 0.52),
            border: Border.all(color: hue.withValues(alpha: 0.18)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  GestureDetector(
                    onTap: () => onOpenUrl(story.articleUrl),
                    child: Text(
                      story.attribution,
                      style: HudPalette.relation.copyWith(
                        color: hue.withValues(alpha: 0.92),
                        decoration: TextDecoration.underline,
                        decorationColor: hue.withValues(alpha: 0.4),
                      ),
                    ),
                  ),
                  Text('·', style: HudPalette.relation),
                  GestureDetector(
                    onTap: () => onOpenUrl(WikipediaExtract.licenseUrl),
                    child: Text(
                      WikipediaExtract.licenseName,
                      style: HudPalette.relation.copyWith(
                        color: hue.withValues(alpha: 0.85),
                        decoration: TextDecoration.underline,
                        decorationColor: hue.withValues(alpha: 0.4),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              GestureDetector(
                onTap: () => onOpenUrl(story.articleUrl),
                child: Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(vertical: 11),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(color: hue.withValues(alpha: 0.42)),
                    color: hue.withValues(alpha: 0.08),
                  ),
                  alignment: Alignment.center,
                  child: Text(
                    story.hasMoreSections
                        ? 'READ FULL ARTICLE ON WIKIPEDIA'
                        : 'OPEN ON WIKIPEDIA',
                    style: HudPalette.telemetry.copyWith(
                      color: hue,
                      letterSpacing: 1.9,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _SectionHeading extends StatelessWidget {
  const _SectionHeading({required this.title, required this.hue});

  final String title;
  final Color hue;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Container(
        width: 28,
        height: 2,
        decoration: BoxDecoration(
          color: hue.withValues(alpha: 0.7),
          borderRadius: BorderRadius.circular(2),
        ),
      ),
      const SizedBox(height: 8),
      Text(
        title,
        style: HudPalette.nodeName.copyWith(
          fontSize: 20,
          height: 1.2,
          fontWeight: FontWeight.w600,
        ),
      ),
    ],
  );
}

class _ArticleSkeleton extends StatelessWidget {
  const _ArticleSkeleton();

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final width in const [1.0, 0.96, 0.98, 0.72, 1.0, 0.92, 0.58])
          Padding(
            padding: const EdgeInsets.only(bottom: 11),
            child: FractionallySizedBox(
              widthFactor: width,
              child: Container(
                height: 10,
                decoration: BoxDecoration(
                  color: HudPalette.aqua.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(3),
                ),
              ),
            ),
          ),
        const SizedBox(height: 6),
        Text('LOADING ARTICLE', style: HudPalette.telemetry),
      ],
    );
  }
}

class _ArticleFailure extends StatelessWidget {
  const _ArticleFailure({
    required this.message,
    required this.hue,
    required this.onRetry,
  });

  final String message;
  final Color hue;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(
        message,
        style: const TextStyle(
          fontSize: 14,
          height: 1.55,
          color: Color(0xFF7E97A4),
        ),
      ),
      const SizedBox(height: 12),
      GestureDetector(
        onTap: onRetry,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: hue.withValues(alpha: 0.4)),
          ),
          child: Text('RETRY', style: HudPalette.telemetry.copyWith(color: hue)),
        ),
      ),
    ],
  );
}

/// Compact Wikidata fact dossier styled as an "At a Glance" sidebar card.
class _FactDossierSection extends StatelessWidget {
  const _FactDossierSection({
    required this.future,
    required this.hue,
    required this.onOpenUrl,
  });

  final Future<WikidataProfile> future;
  final Color hue;
  final Future<void> Function(Uri) onOpenUrl;

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<WikidataProfile>(
      future: future,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return Text('ASSEMBLING FACT DOSSIER', style: HudPalette.telemetry);
        }
        if (snapshot.hasError || !snapshot.hasData) {
          return Text(
            'Structured facts will appear when Wikidata is reachable.',
            style: HudPalette.relation.copyWith(
              color: hue.withValues(alpha: 0.72),
            ),
          );
        }
        final profile = snapshot.requireData;
        final groups = <(String, List<WikidataFact>)>[];
        for (final section in WikidataProfile.sectionOrder) {
          final facts = profile
              .factsFor(section.$1)
              .take(6)
              .toList(growable: false);
          if (facts.isNotEmpty) {
            groups.add((section.$2, facts));
          }
        }
        if (groups.isEmpty) return const SizedBox.shrink();

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Expanded(
                  child: Text(
                    'AT A GLANCE',
                    style: HudPalette.telemetry.copyWith(
                      color: hue,
                      letterSpacing: 2.2,
                    ),
                  ),
                ),
                Text(
                  'WIKIDATA · CC0',
                  style: HudPalette.relation.copyWith(color: HudPalette.aquaDim),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.fromLTRB(15, 14, 15, 10),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(16),
                color: HudPalette.deepField.withValues(alpha: 0.62),
                border: Border.all(color: hue.withValues(alpha: 0.16)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (var g = 0; g < groups.length; g++) ...[
                    if (g > 0) ...[
                      const SizedBox(height: 8),
                      _Rule(hue: hue),
                      const SizedBox(height: 10),
                    ],
                    Text(
                      groups[g].$1,
                      style: HudPalette.telemetry.copyWith(
                        fontSize: 9,
                        color: hue,
                        letterSpacing: 1.8,
                      ),
                    ),
                    const SizedBox(height: 6),
                    for (final fact in groups[g].$2)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 5),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            SizedBox(
                              width: 104,
                              child: Text(
                                fact.propertyLabel.toUpperCase(),
                                style: HudPalette.telemetry.copyWith(
                                  fontSize: 8.5,
                                  color: hue.withValues(alpha: 0.7),
                                ),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                fact.displayValue,
                                style: const TextStyle(
                                  fontSize: 13.5,
                                  height: 1.35,
                                  color: HudPalette.ice,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 10),
            GestureDetector(
              onTap: () => onOpenUrl(
                Uri.parse('https://www.wikidata.org/wiki/${profile.qid}'),
              ),
              child: Text(
                'VIEW WIKIDATA RECORD · CC0 PUBLIC DOMAIN',
                style: HudPalette.telemetry.copyWith(
                  fontSize: 9,
                  color: hue.withValues(alpha: 0.85),
                  decoration: TextDecoration.underline,
                  decorationColor: hue.withValues(alpha: 0.4),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _ConnectedNodesSection extends StatelessWidget {
  const _ConnectedNodesSection({
    required this.neighbors,
    required this.hue,
    required this.onSelectNeighbor,
  });

  final List<WikidataNeighbor> neighbors;
  final Color hue;
  final ValueChanged<String> onSelectNeighbor;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'FOLLOW THE GRAPH',
          style: HudPalette.telemetry.copyWith(color: hue, letterSpacing: 2.2),
        ),
        const SizedBox(height: 6),
        Text(
          '${neighbors.length.toString().padLeft(2, '0')} live connections · tap any topic to travel there',
          style: HudPalette.relation.copyWith(
            color: HudPalette.ice.withValues(alpha: 0.58),
          ),
        ),
        const SizedBox(height: 14),
        for (final n in neighbors)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => onSelectNeighbor(n.node.qid),
              child: Container(
                padding: const EdgeInsets.fromLTRB(13, 11, 12, 11),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(13),
                  color: HudPalette.deepField.withValues(alpha: 0.56),
                  border: Border.all(
                    color: n.node.category.color.withValues(alpha: 0.2),
                  ),
                ),
                child: Row(
                  children: [
                    Container(
                      width: 8,
                      height: 8,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: n.node.category.color,
                        boxShadow: [
                          BoxShadow(
                            color: n.node.category.color.withValues(alpha: 0.6),
                            blurRadius: 7,
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            n.node.label,
                            style: const TextStyle(
                              fontSize: 14.5,
                              fontWeight: FontWeight.w500,
                              height: 1.25,
                              color: HudPalette.ice,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            n.phrasing.toUpperCase(),
                            style: HudPalette.relation.copyWith(fontSize: 8.5),
                          ),
                        ],
                      ),
                    ),
                    Icon(
                      CupertinoIcons.chevron_right,
                      size: 14,
                      color: n.node.category.color.withValues(alpha: 0.7),
                    ),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }
}

class _Rule extends StatelessWidget {
  const _Rule({required this.hue});

  final Color hue;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 1,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [
            hue.withValues(alpha: 0),
            hue.withValues(alpha: 0.32),
            hue.withValues(alpha: 0),
          ],
        ),
      ),
    );
  }
}

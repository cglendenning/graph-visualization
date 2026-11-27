import 'dart:async';
import 'dart:io';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:just_audio/just_audio.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:video_player/video_player.dart';

import '../models/wikimedia_image.dart';
import '../models/wikimedia_media.dart';
import '../services/wikimedia_image_service.dart';
import '../theme/hud_palette.dart';

/// Editorial photograph card with caption, Wikimedia Commons attribution,
/// and tap-to-zoom lightbox support.
class EditorialPhotoCard extends StatelessWidget {
  const EditorialPhotoCard({
    super.key,
    required this.image,
    required this.hue,
    this.isHero = false,
  });

  final WikimediaImage image;
  final Color hue;
  final bool isHero;

  Future<void> _openUrl(Uri url) =>
      launchUrl(url, mode: LaunchMode.externalApplication);

  void _openLightbox(BuildContext context) {
    Navigator.of(context).push(
      PageRouteBuilder<void>(
        opaque: false,
        barrierColor: Colors.black.withValues(alpha: 0.92),
        pageBuilder: (_, _, _) => PhotoLightboxScreen(image: image, hue: hue),
        transitionsBuilder: (_, animation, _, child) =>
            FadeTransition(opacity: animation, child: child),
      ),
    );
  }

  double get _frameAspect {
    final natural = image.aspectRatio;
    if (natural == null) return isHero ? 16 / 10 : 16 / 10;
    // Clamp tall portraits so they don't dominate the entire viewport while
    // keeping natural framing for landscapes and squares.
    return natural.clamp(isHero ? 1.05 : 1.15, 1.85);
  }

  @override
  Widget build(BuildContext context) {
    final caption = image.editorialCaption;
    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(isHero ? 18 : 14),
        border: Border.all(
          color: hue.withValues(alpha: isHero ? 0.30 : 0.18),
        ),
        color: HudPalette.deepField.withValues(alpha: 0.72),
        boxShadow: [
          BoxShadow(
            color: hue.withValues(alpha: isHero ? 0.12 : 0.06),
            blurRadius: isHero ? 26 : 16,
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          GestureDetector(
            onTap: () => _openLightbox(context),
            child: Stack(
              children: [
                AspectRatio(
                  aspectRatio: _frameAspect,
                  child: _CommonsImageView(
                    image: image,
                    hue: hue,
                    fit: BoxFit.cover,
                  ),
                ),
                Positioned(
                  right: 10,
                  bottom: 10,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      color: HudPalette.voidBlack.withValues(alpha: 0.68),
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(
                        color: HudPalette.ice.withValues(alpha: 0.18),
                      ),
                    ),
                    child: const Icon(
                      CupertinoIcons.fullscreen,
                      size: 13,
                      color: HudPalette.ice,
                    ),
                  ),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 11, 14, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (caption != null) ...[
                  Text(
                    caption,
                    maxLines: isHero ? 4 : 3,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 13,
                      height: 1.45,
                      color: Color(0xFFC8D8E4),
                    ),
                  ),
                  const SizedBox(height: 8),
                ],
                Wrap(
                  spacing: 10,
                  runSpacing: 5,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      image.attribution,
                      style: HudPalette.relation.copyWith(
                        color: HudPalette.ice.withValues(alpha: 0.56),
                        height: 1.35,
                      ),
                    ),
                    _SmallLink(
                      label: 'COMMONS',
                      hue: hue,
                      onTap: () => _openUrl(image.filePageUrl),
                    ),
                    if (image.licenseUrl != null)
                      _SmallLink(
                        label: 'LICENSE',
                        hue: hue,
                        onTap: () => _openUrl(image.licenseUrl!),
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

/// Horizontal photo-essay strip for additional Commons photography.
class PhotoGalleryStrip extends StatelessWidget {
  const PhotoGalleryStrip({
    super.key,
    required this.images,
    required this.hue,
  });

  final List<WikimediaImage> images;
  final Color hue;

  @override
  Widget build(BuildContext context) {
    if (images.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text(
              'PHOTO ARCHIVE',
              style: HudPalette.telemetry.copyWith(
                color: hue,
                letterSpacing: 2.2,
              ),
            ),
            const Spacer(),
            Text(
              '${images.length} MORE · TAP TO EXPAND',
              style: HudPalette.relation.copyWith(color: HudPalette.aquaDim),
            ),
          ],
        ),
        const SizedBox(height: 12),
        SizedBox(
          height: 204,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            itemCount: images.length,
            separatorBuilder: (_, _) => const SizedBox(width: 12),
            itemBuilder: (context, index) {
              final img = images[index];
              return GestureDetector(
                onTap: () => Navigator.of(context).push(
                  PageRouteBuilder<void>(
                    opaque: false,
                    barrierColor: Colors.black.withValues(alpha: 0.92),
                    pageBuilder: (_, _, _) =>
                        PhotoLightboxScreen(image: img, hue: hue),
                    transitionsBuilder: (_, animation, _, child) =>
                        FadeTransition(opacity: animation, child: child),
                  ),
                ),
                child: Container(
                  width: 218,
                  clipBehavior: Clip.antiAlias,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: hue.withValues(alpha: 0.22)),
                    color: HudPalette.deepField.withValues(alpha: 0.72),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(
                        height: 132,
                        width: double.infinity,
                        child: _CommonsImageView(
                          image: img,
                          hue: hue,
                          fit: BoxFit.cover,
                        ),
                      ),
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                img.editorialCaption ?? img.credit,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 11.5,
                                  height: 1.32,
                                  color: Color(0xFFC8D8E4),
                                ),
                              ),
                              const Spacer(),
                              Text(
                                img.licenseName,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: HudPalette.relation.copyWith(
                                  color: hue.withValues(alpha: 0.72),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

/// Full-screen pinch-to-zoom lightbox with complete caption & license credit.
class PhotoLightboxScreen extends StatelessWidget {
  const PhotoLightboxScreen({
    super.key,
    required this.image,
    required this.hue,
  });

  final WikimediaImage image;
  final Color hue;

  Future<void> _openUrl(Uri url) =>
      launchUrl(url, mode: LaunchMode.externalApplication);

  @override
  Widget build(BuildContext context) {
    final caption = image.editorialCaption;
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: SafeArea(
        child: Column(
          children: [
            Align(
              alignment: Alignment.centerRight,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => Navigator.of(context).pop(),
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 7,
                    ),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(999),
                      color: HudPalette.deepField.withValues(alpha: 0.85),
                      border: Border.all(color: hue.withValues(alpha: 0.35)),
                    ),
                    child: Text(
                      'CLOSE',
                      style: HudPalette.telemetry.copyWith(color: HudPalette.ice),
                    ),
                  ),
                ),
              ),
            ),
            Expanded(
              child: InteractiveViewer(
                minScale: 0.8,
                maxScale: 4.0,
                child: Center(
                  child: _CommonsImageView(
                    image: image,
                    hue: hue,
                    fit: BoxFit.contain,
                  ),
                ),
              ),
            ),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.fromLTRB(20, 14, 20, 18),
              decoration: BoxDecoration(
                color: HudPalette.voidBlack.withValues(alpha: 0.85),
                border: Border(
                  top: BorderSide(color: hue.withValues(alpha: 0.22)),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (caption != null) ...[
                    Text(
                      caption,
                      style: const TextStyle(
                        fontSize: 13.5,
                        height: 1.45,
                        color: HudPalette.ice,
                      ),
                    ),
                    const SizedBox(height: 8),
                  ],
                  Wrap(
                    spacing: 12,
                    runSpacing: 6,
                    children: [
                      Text(
                        image.attribution,
                        style: HudPalette.relation.copyWith(
                          color: HudPalette.ice.withValues(alpha: 0.65),
                        ),
                      ),
                      _SmallLink(
                        label: 'COMMONS FILE',
                        hue: hue,
                        onTap: () => _openUrl(image.filePageUrl),
                      ),
                      if (image.licenseUrl != null)
                        _SmallLink(
                          label: 'LICENSE',
                          hue: hue,
                          onTap: () => _openUrl(image.licenseUrl!),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Native inline audio player card backed by `just_audio` streaming Wikimedia
/// Commons transcoded MP3 audio with lazy initialization and graceful fallback.
class InlineAudioCard extends StatefulWidget {
  const InlineAudioCard({
    super.key,
    required this.clip,
    required this.hue,
  });

  final WikimediaMediaClip clip;
  final Color hue;

  @override
  State<InlineAudioCard> createState() => _InlineAudioCardState();
}

class _InlineAudioCardState extends State<InlineAudioCard> {
  AudioPlayer? _player;
  StreamSubscription<PlayerState>? _stateSub;
  StreamSubscription<Duration>? _positionSub;
  StreamSubscription<Duration?>? _durationSub;

  bool _loading = false;
  bool _playing = false;
  String? _error;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;

  @override
  void initState() {
    super.initState();
    final seconds = widget.clip.durationSeconds;
    if (seconds != null && seconds > 0) {
      _duration = Duration(milliseconds: (seconds * 1000).round());
    }
  }

  @override
  void dispose() {
    _stateSub?.cancel();
    _positionSub?.cancel();
    _durationSub?.cancel();
    _player?.dispose();
    super.dispose();
  }

  Future<void> _togglePlay() async {
    if (_loading) return;
    final existing = _player;
    if (existing != null) {
      if (_playing) {
        await existing.pause();
      } else {
        if (_duration > Duration.zero && _position >= _duration) {
          await existing.seek(Duration.zero);
        }
        await existing.play();
      }
      return;
    }

    setState(() {
      _loading = true;
      _error = null;
    });

    final player = AudioPlayer();
    _player = player;

    _stateSub = player.playerStateStream.listen((state) {
      if (!mounted) return;
      final completed = state.processingState == ProcessingState.completed;
      setState(() {
        _playing = state.playing && !completed;
        _loading =
            state.processingState == ProcessingState.loading ||
            state.processingState == ProcessingState.buffering;
        if (completed) {
          _position = _duration;
        }
      });
    });

    _positionSub = player.positionStream.listen((pos) {
      if (mounted) setState(() => _position = pos);
    });

    _durationSub = player.durationStream.listen((dur) {
      if (mounted && dur != null && dur > Duration.zero) {
        setState(() => _duration = dur);
      }
    });

    try {
      await player.setAudioSource(
        AudioSource.uri(
          widget.clip.streamUrl,
          headers: WikimediaImageService.mediaHeaders,
        ),
      );
      if (!mounted) return;
      await player.play();
    } on Object {
      if (!mounted) return;
      await _stateSub?.cancel();
      await _positionSub?.cancel();
      await _durationSub?.cancel();
      await player.dispose();
      _player = null;
      setState(() {
        _loading = false;
        _playing = false;
        _error = 'Audio stream unavailable in-app.';
      });
    }
  }

  Future<void> _seek(double fraction) async {
    final player = _player;
    if (player == null || _duration <= Duration.zero) return;
    final target = Duration(
      milliseconds: (_duration.inMilliseconds * fraction).round(),
    );
    await player.seek(target);
  }

  Future<void> _openUrl(Uri url) =>
      launchUrl(url, mode: LaunchMode.externalApplication);

  static String _fmt(Duration d) {
    final total = d.inSeconds;
    final h = total ~/ 3600;
    final m = (total % 3600) ~/ 60;
    final s = (total % 60).toString().padLeft(2, '0');
    return h > 0 ? '$h:${m.toString().padLeft(2, '0')}:$s' : '$m:$s';
  }

  @override
  Widget build(BuildContext context) {
    final hue = widget.hue;
    final progress = _duration.inMilliseconds > 0
        ? (_position.inMilliseconds / _duration.inMilliseconds).clamp(0.0, 1.0)
        : 0.0;

    return Container(
      padding: const EdgeInsets.fromLTRB(14, 13, 14, 12),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
        color: HudPalette.deepField.withValues(alpha: 0.78),
        border: Border.all(color: hue.withValues(alpha: 0.28)),
        boxShadow: [
          BoxShadow(color: hue.withValues(alpha: 0.09), blurRadius: 20),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                CupertinoIcons.waveform,
                size: 13,
                color: hue,
              ),
              const SizedBox(width: 6),
              Text(
                widget.clip.badgeLabel,
                style: HudPalette.telemetry.copyWith(
                  color: hue,
                  letterSpacing: 1.9,
                ),
              ),
              const Spacer(),
              if (_duration > Duration.zero)
                Text(
                  _player != null
                      ? '${_fmt(_position)} / ${_fmt(_duration)}'
                      : _fmt(_duration),
                  style: HudPalette.telemetry.copyWith(
                    color: HudPalette.ice.withValues(alpha: 0.7),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              GestureDetector(
                onTap: _togglePlay,
                child: Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: hue.withValues(alpha: 0.16),
                    border: Border.all(color: hue.withValues(alpha: 0.65)),
                  ),
                  alignment: Alignment.center,
                  child: _loading
                      ? SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 1.8,
                            color: hue,
                          ),
                        )
                      : Icon(
                          _playing
                              ? CupertinoIcons.pause_fill
                              : CupertinoIcons.play_fill,
                          size: 20,
                          color: hue,
                        ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      widget.clip.displayTitle,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w500,
                        height: 1.3,
                        color: HudPalette.ice,
                      ),
                    ),
                    const SizedBox(height: 6),
                    SliderTheme(
                      data: SliderTheme.of(context).copyWith(
                        trackHeight: 2.5,
                        thumbShape: const RoundSliderThumbShape(
                          enabledThumbRadius: 5,
                        ),
                        overlayShape: const RoundSliderOverlayShape(
                          overlayRadius: 12,
                        ),
                        activeTrackColor: hue,
                        inactiveTrackColor: hue.withValues(alpha: 0.2),
                        thumbColor: hue,
                      ),
                      child: Slider(
                        value: progress,
                        onChanged: _player != null ? _seek : null,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (_error != null) ...[
            const SizedBox(height: 6),
            Row(
              children: [
                Expanded(
                  child: Text(
                    _error!,
                    style: HudPalette.relation.copyWith(
                      color: const Color(0xFFFFB259),
                    ),
                  ),
                ),
                _SmallLink(
                  label: 'PLAY ON COMMONS',
                  hue: hue,
                  onTap: () => _openUrl(widget.clip.filePageUrl),
                ),
              ],
            ),
          ],
          const SizedBox(height: 6),
          Wrap(
            spacing: 10,
            runSpacing: 4,
            children: [
              Text(
                widget.clip.attribution,
                style: HudPalette.relation.copyWith(
                  color: HudPalette.ice.withValues(alpha: 0.54),
                ),
              ),
              _SmallLink(
                label: 'COMMONS',
                hue: hue,
                onTap: () => _openUrl(widget.clip.filePageUrl),
              ),
              if (widget.clip.licenseUrl != null)
                _SmallLink(
                  label: 'LICENSE',
                  hue: hue,
                  onTap: () => _openUrl(widget.clip.licenseUrl!),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Native inline video player card backed by `video_player`. Starts on the
/// Wikimedia Commons poster thumbnail and initializes streaming only on tap.
class InlineVideoCard extends StatefulWidget {
  const InlineVideoCard({
    super.key,
    required this.clip,
    required this.hue,
  });

  final WikimediaMediaClip clip;
  final Color hue;

  @override
  State<InlineVideoCard> createState() => _InlineVideoCardState();
}

class _InlineVideoCardState extends State<InlineVideoCard> {
  VideoPlayerController? _controller;
  bool _initializing = false;
  bool _muted = false;
  String? _error;

  @override
  void dispose() {
    _controller?.removeListener(_onTick);
    _controller?.dispose();
    super.dispose();
  }

  void _onTick() {
    if (mounted) setState(() {});
  }

  Future<void> _startOrToggle() async {
    final existing = _controller;
    if (existing != null && existing.value.isInitialized) {
      if (existing.value.isPlaying) {
        await existing.pause();
      } else {
        if (existing.value.position >= existing.value.duration) {
          await existing.seekTo(Duration.zero);
        }
        await existing.play();
      }
      return;
    }

    if (_initializing) return;
    setState(() {
      _initializing = true;
      _error = null;
    });

    final controller = VideoPlayerController.networkUrl(
      widget.clip.streamUrl,
      httpHeaders: WikimediaImageService.mediaHeaders,
    );
    try {
      await controller.initialize();
      if (!mounted) {
        await controller.dispose();
        return;
      }
      controller.addListener(_onTick);
      setState(() {
        _controller = controller;
        _initializing = false;
      });
      await controller.play();
    } on Object {
      await controller.dispose();
      if (!mounted) return;
      setState(() {
        _initializing = false;
        _error = 'Video codec could not play inline on this device.';
      });
    }
  }

  Future<void> _toggleMute() async {
    final controller = _controller;
    if (controller == null) return;
    _muted = !_muted;
    await controller.setVolume(_muted ? 0 : 1);
    if (mounted) setState(() {});
  }

  Future<void> _openUrl(Uri url) =>
      launchUrl(url, mode: LaunchMode.externalApplication);

  static String _fmt(Duration d) {
    final total = d.inSeconds;
    final m = total ~/ 60;
    final s = (total % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  @override
  Widget build(BuildContext context) {
    final hue = widget.hue;
    final controller = _controller;
    final ready = controller != null && controller.value.isInitialized;
    final isPlaying = ready && controller.value.isPlaying;
    final duration = ready ? controller.value.duration : Duration.zero;
    final position = ready ? controller.value.position : Duration.zero;
    final aspect = ready && controller.value.aspectRatio > 0
        ? controller.value.aspectRatio.clamp(0.85, 2.1)
        : widget.clip.aspectRatio;

    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
        color: HudPalette.deepField.withValues(alpha: 0.78),
        border: Border.all(color: hue.withValues(alpha: 0.28)),
        boxShadow: [
          BoxShadow(color: hue.withValues(alpha: 0.1), blurRadius: 22),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AspectRatio(
            aspectRatio: aspect,
            child: GestureDetector(
              onTap: _startOrToggle,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  if (ready)
                    VideoPlayer(controller)
                  else if (widget.clip.posterUrl != null)
                    Image.network(
                      widget.clip.posterUrl.toString(),
                      headers: WikimediaImageService.mediaHeaders,
                      fit: BoxFit.cover,
                      errorBuilder: (_, _, _) => Container(
                        color: HudPalette.voidBlack,
                      ),
                    )
                  else
                    Container(color: HudPalette.voidBlack),
                  if (!isPlaying)
                    DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [
                            Colors.black.withValues(alpha: 0.35),
                            Colors.black.withValues(alpha: 0.15),
                            Colors.black.withValues(alpha: 0.55),
                          ],
                        ),
                      ),
                    ),
                  Positioned(
                    top: 10,
                    left: 12,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: HudPalette.voidBlack.withValues(alpha: 0.72),
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(color: hue.withValues(alpha: 0.4)),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            CupertinoIcons.videocam_fill,
                            size: 11,
                            color: hue,
                          ),
                          const SizedBox(width: 5),
                          Text(
                            widget.clip.formattedDuration != null
                                ? '${widget.clip.badgeLabel} · ${widget.clip.formattedDuration}'
                                : widget.clip.badgeLabel,
                            style: HudPalette.telemetry.copyWith(
                              fontSize: 9,
                              color: HudPalette.ice,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  if (!isPlaying)
                    Center(
                      child: Container(
                        width: 58,
                        height: 58,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: HudPalette.voidBlack.withValues(alpha: 0.72),
                          border: Border.all(
                            color: hue.withValues(alpha: 0.8),
                            width: 1.5,
                          ),
                          boxShadow: [
                            BoxShadow(
                              color: hue.withValues(alpha: 0.3),
                              blurRadius: 18,
                            ),
                          ],
                        ),
                        alignment: Alignment.center,
                        child: _initializing
                            ? SizedBox(
                                width: 22,
                                height: 22,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: hue,
                                ),
                              )
                            : Icon(
                                CupertinoIcons.play_fill,
                                size: 26,
                                color: hue,
                              ),
                      ),
                    ),
                  if (ready)
                    Positioned(
                      left: 10,
                      right: 10,
                      bottom: 8,
                      child: Row(
                        children: [
                          GestureDetector(
                            onTap: _startOrToggle,
                            child: Icon(
                              isPlaying
                                  ? CupertinoIcons.pause_fill
                                  : CupertinoIcons.play_fill,
                              size: 16,
                              color: HudPalette.ice,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: VideoProgressIndicator(
                              controller,
                              allowScrubbing: true,
                              padding: const EdgeInsets.symmetric(vertical: 6),
                              colors: VideoProgressColors(
                                playedColor: hue,
                                bufferedColor: hue.withValues(alpha: 0.35),
                                backgroundColor: Colors.white.withValues(
                                  alpha: 0.18,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            '${_fmt(position)}/${_fmt(duration)}',
                            style: HudPalette.telemetry.copyWith(
                              fontSize: 9,
                              color: HudPalette.ice,
                            ),
                          ),
                          const SizedBox(width: 8),
                          GestureDetector(
                            onTap: _toggleMute,
                            child: Icon(
                              _muted
                                  ? CupertinoIcons.volume_off
                                  : CupertinoIcons.volume_up,
                              size: 16,
                              color: HudPalette.ice,
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 11, 14, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  widget.clip.displayTitle,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 13.5,
                    height: 1.4,
                    color: Color(0xFFC8D8E4),
                  ),
                ),
                if (_error != null) ...[
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          _error!,
                          style: HudPalette.relation.copyWith(
                            color: const Color(0xFFFFB259),
                          ),
                        ),
                      ),
                      _SmallLink(
                        label: 'WATCH ON COMMONS',
                        hue: hue,
                        onTap: () => _openUrl(widget.clip.filePageUrl),
                      ),
                    ],
                  ),
                ],
                const SizedBox(height: 7),
                Wrap(
                  spacing: 10,
                  runSpacing: 4,
                  children: [
                    Text(
                      widget.clip.attribution,
                      style: HudPalette.relation.copyWith(
                        color: HudPalette.ice.withValues(alpha: 0.56),
                      ),
                    ),
                    _SmallLink(
                      label: 'COMMONS',
                      hue: hue,
                      onTap: () => _openUrl(widget.clip.filePageUrl),
                    ),
                    if (widget.clip.licenseUrl != null)
                      _SmallLink(
                        label: 'LICENSE',
                        hue: hue,
                        onTap: () => _openUrl(widget.clip.licenseUrl!),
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

class _CommonsImageView extends StatelessWidget {
  const _CommonsImageView({
    required this.image,
    required this.hue,
    required this.fit,
  });

  final WikimediaImage image;
  final Color hue;
  final BoxFit fit;

  @override
  Widget build(BuildContext context) {
    final localPath = image.localPath;
    if (localPath != null) {
      return Image.file(
        File(localPath),
        fit: fit,
        errorBuilder: (_, _, _) => _fallback(),
      );
    }
    return Image.network(
      image.imageUrl.toString(),
      headers: WikimediaImageService.mediaHeaders,
      fit: fit,
      errorBuilder: (_, _, _) => _fallback(),
      loadingBuilder: (context, child, progress) => progress == null
          ? child
          : Container(
              color: HudPalette.voidBlack.withValues(alpha: 0.5),
              alignment: Alignment.center,
              child: CircularProgressIndicator(
                strokeWidth: 1.2,
                color: hue.withValues(alpha: 0.7),
              ),
            ),
    );
  }

  Widget _fallback() => Container(
    color: HudPalette.voidBlack.withValues(alpha: 0.6),
    alignment: Alignment.center,
    child: Text('IMAGE UNAVAILABLE', style: HudPalette.telemetry),
  );
}

class _SmallLink extends StatelessWidget {
  const _SmallLink({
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
        fontSize: 9,
        color: hue,
        decoration: TextDecoration.underline,
        decorationColor: hue.withValues(alpha: 0.5),
      ),
    ),
  );
}

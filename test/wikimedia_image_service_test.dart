import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:perihelion/models/wikimedia_media.dart';
import 'package:perihelion/services/wikimedia_image_service.dart';

void main() {
  test('normalizes Wikidata Special:FilePath URIs into File: titles', () {
    final normalized = WikimediaImageService.normalizeFileName(
      'http://commons.wikimedia.org/wiki/Special:FilePath/Albert%20Einstein%20Head.jpg',
    );
    expect(normalized, 'File:Albert Einstein Head.jpg');

    final url = WikimediaImageService.endpointFor(
      'http://commons.wikimedia.org/wiki/Special:FilePath/Albert%20Einstein%20Head.jpg',
    );
    expect(url.queryParameters['titles'], 'File:Albert Einstein Head.jpg');
  });

  test('resolves a Commons image with credit and license metadata', () async {
    final service = WikimediaImageService(
      fetcher: (_) async => jsonEncode({
        'query': {
          'pages': [
            {
              'title': 'File:Ocean.jpg',
              'imageinfo': [
                {
                  'thumburl': 'https://upload.wikimedia.org/ocean.jpg',
                  'descriptionurl':
                      'https://commons.wikimedia.org/wiki/File:Ocean.jpg',
                  'width': 1200,
                  'height': 800,
                  'extmetadata': {
                    'Artist': {'value': '<b>Jane Doe</b>'},
                    'LicenseShortName': {'value': 'CC BY-SA 4.0'},
                    'LicenseUrl': {
                      'value':
                          'https://creativecommons.org/licenses/by-sa/4.0/',
                    },
                  },
                },
              ],
            },
          ],
        },
      }),
    );

    final image = await service.imageFor('File:Ocean.jpg');

    expect(image, isNotNull);
    expect(image!.credit, 'Jane Doe');
    expect(image.licenseName, 'CC BY-SA 4.0');
    expect(image.licenseUrl!.toString(), contains('creativecommons.org'));
    expect(image.filePageUrl.host, 'commons.wikimedia.org');
  });

  test('does not render a Commons file without license metadata', () async {
    final service = WikimediaImageService(
      fetcher: (_) async => jsonEncode({
        'query': {
          'pages': [
            {
              'title': 'File:Unknown.jpg',
              'imageinfo': [
                {
                  'url': 'https://upload.wikimedia.org/unknown.jpg',
                  'descriptionurl':
                      'https://commons.wikimedia.org/wiki/File:Unknown.jpg',
                  'extmetadata': <String, dynamic>{},
                },
              ],
            },
          ],
        },
      }),
    );

    expect(await service.imageFor('File:Unknown.jpg'), isNull);
  });

  test('rejects NonFree, Fair use, NC, ND, and GFDL-only licenses', () async {
    Future<bool> allowed(Map<String, dynamic> extmetadata) async {
      final service = WikimediaImageService(
        fetcher: (_) async => jsonEncode({
          'query': {
            'pages': [
              {
                'title': 'File:Check.jpg',
                'imageinfo': [
                  {
                    'thumburl': 'https://upload.wikimedia.org/check.jpg',
                    'descriptionurl':
                        'https://commons.wikimedia.org/wiki/File:Check.jpg',
                    'extmetadata': extmetadata,
                  },
                ],
              },
            ],
          },
        }),
      );
      return (await service.imageFor('File:Check.jpg')) != null;
    }

    expect(
      await allowed({
        'Artist': {'value': 'Studio'},
        'LicenseShortName': {'value': 'CC BY-NC 4.0'},
        'LicenseUrl': {'value': 'https://creativecommons.org/licenses/by-nc/4.0/'},
      }),
      isFalse,
    );
    expect(
      await allowed({
        'Artist': {'value': 'Studio'},
        'LicenseShortName': {'value': 'CC BY-ND 4.0'},
        'LicenseUrl': {'value': 'https://creativecommons.org/licenses/by-nd/4.0/'},
      }),
      isFalse,
    );
    expect(
      await allowed({
        'Artist': {'value': 'Studio'},
        'LicenseShortName': {'value': 'Fair use'},
        'NonFree': {'value': 'true'},
      }),
      isFalse,
    );
    expect(
      await allowed({
        'Artist': {'value': 'Author'},
        'LicenseShortName': {'value': 'GFDL'},
        'LicenseUrl': {'value': 'https://www.gnu.org/copyleft/fdl.html'},
      }),
      isFalse,
    );
    expect(
      await allowed({
        'Attribution': {'value': 'Photo by Specific Attribution'},
        'Artist': {'value': 'Generic Artist'},
        'LicenseShortName': {'value': 'CC BY 4.0'},
        'LicenseUrl': {'value': 'https://creativecommons.org/licenses/by/4.0/'},
      }),
      isTrue,
    );
  });

  group('mediaBundleFor', () {
    String fakeMediaList() => jsonEncode({
      'items': [
        {
          'title': 'File:Commons-logo.svg',
          'type': 'image',
          'showInGallery': true,
          'section_id': 0,
        },
        {
          'title': 'File:Apollo_11_Moon.jpg',
          'type': 'image',
          'leadImage': true,
          'showInGallery': true,
          'section_id': 0,
          'caption': {'text': 'Buzz Aldrin on the Moon.'},
        },
        {
          'title': 'File:Saturn_V_Launch.jpg',
          'type': 'image',
          'showInGallery': true,
          'section_id': 2,
          'caption': {'text': 'Saturn V lifts off from Pad 39A.'},
        },
        {
          'title': 'File:Neil_Armstrong.ogg',
          'type': 'audio',
          'audio_type': 'generic',
          'section_id': 5,
          'caption': {'text': 'One small step for man.'},
        },
        {
          'title': 'File:Apollo_Landing.ogv',
          'type': 'video',
          'section_id': 4,
          'caption': {'text': 'Eagle descends to Tranquility Base.'},
        },
      ],
    });

    String fakeImageInfo() => jsonEncode({
      'query': {
        'pages': [
          {
            'title': 'File:Apollo 11 Moon.jpg',
            'imageinfo': [
              {
                'thumburl': 'https://upload.wikimedia.org/moon.jpg',
                'descriptionurl':
                    'https://commons.wikimedia.org/wiki/File:Apollo_11_Moon.jpg',
                'thumbwidth': 1200,
                'thumbheight': 900,
                'extmetadata': {
                  'Artist': {'value': 'NASA'},
                  'LicenseShortName': {'value': 'Public domain'},
                },
              },
            ],
          },
          {
            'title': 'File:Saturn V Launch.jpg',
            'imageinfo': [
              {
                'thumburl': 'https://upload.wikimedia.org/launch.jpg',
                'descriptionurl':
                    'https://commons.wikimedia.org/wiki/File:Saturn_V_Launch.jpg',
                'thumbwidth': 1000,
                'thumbheight': 800,
                'extmetadata': {
                  'Artist': {'value': 'NASA'},
                  'LicenseShortName': {'value': 'Public domain'},
                },
              },
            ],
          },
        ],
      },
    });

    String fakeVideoInfo() => jsonEncode({
      'query': {
        'pages': [
          {
            'title': 'File:Neil Armstrong.ogg',
            'videoinfo': [
              {
                'url': 'https://upload.wikimedia.org/armstrong.ogg',
                'descriptionurl':
                    'https://commons.wikimedia.org/wiki/File:Neil_Armstrong.ogg',
                'duration': 7.7,
                'mime': 'application/ogg',
                'derivatives': [
                  {
                    'type': 'audio/mpeg',
                    'src':
                        'https://upload.wikimedia.org/transcoded/armstrong.ogg.mp3',
                  },
                ],
                'extmetadata': {
                  'Artist': {'value': 'NASA'},
                  'LicenseShortName': {'value': 'Public domain'},
                },
              },
            ],
          },
          {
            'title': 'File:Apollo Landing.ogv',
            'videoinfo': [
              {
                'url': 'https://upload.wikimedia.org/landing.ogv',
                'thumburl': 'https://thumb.wikimedia.org/landing.jpg',
                'descriptionurl':
                    'https://commons.wikimedia.org/wiki/File:Apollo_Landing.ogv',
                'duration': 270,
                'width': 320,
                'height': 240,
                'mime': 'application/ogg',
                'derivatives': [
                  {
                    'type': 'application/dash+xml',
                    'src': 'https://upload.wikimedia.org/landing.mpd',
                  },
                  {
                    'type': 'video/webm; codecs="vp9, opus"',
                    'src': 'https://upload.wikimedia.org/landing.480p.vp9.webm',
                    'height': 480,
                  },
                  {
                    'type': 'video/quicktime; codecs="mp4v"',
                    'src':
                        'https://upload.wikimedia.org/landing.360p.mpeg4.mov',
                    'height': 360,
                  },
                ],
                'extmetadata': {
                  'Artist': {'value': 'NASA'},
                  'LicenseShortName': {'value': 'Public domain'},
                },
              },
            ],
          },
        ],
      },
    });

    test('resolves hero, gallery, MP3 audio, and Apple-friendly MOV video', () async {
      final service = WikimediaImageService(
        preferAppleCodecs: true,
        fetcher: (url) async {
          if (url.path.contains('/page/media-list/')) return fakeMediaList();
          if (url.queryParameters['prop'] == 'imageinfo') {
            return fakeImageInfo();
          }
          if (url.queryParameters['prop'] == 'videoinfo') {
            return fakeVideoInfo();
          }
          throw StateError('Unexpected url $url');
        },
      );

      final bundle = await service.mediaBundleFor(articleTitle: 'Apollo 11');

      expect(bundle.heroImage, isNotNull);
      expect(bundle.heroImage!.editorialCaption, 'Buzz Aldrin on the Moon.');
      expect(bundle.galleryImages, hasLength(1));
      expect(
        bundle.galleryImages.first.editorialCaption,
        'Saturn V lifts off from Pad 39A.',
      );

      expect(bundle.audioClips, hasLength(1));
      expect(bundle.audioClips.first.kind, WikimediaClipKind.audio);
      expect(
        bundle.audioClips.first.streamUrl.toString(),
        endsWith('.mp3'),
      );
      expect(bundle.audioClips.first.formattedDuration, '0:08');

      expect(bundle.videoClips, hasLength(1));
      expect(bundle.videoClips.first.kind, WikimediaClipKind.video);
      expect(
        bundle.videoClips.first.streamUrl.toString(),
        endsWith('.mov'),
      );
      expect(
        bundle.videoClips.first.posterUrl.toString(),
        'https://thumb.wikimedia.org/landing.jpg',
      );
      expect(bundle.videoClips.first.formattedDuration, '4:30');
    });

    test('prefers WebM video on non-Apple platforms', () async {
      final service = WikimediaImageService(
        preferAppleCodecs: false,
        fetcher: (url) async {
          if (url.path.contains('/page/media-list/')) return fakeMediaList();
          if (url.queryParameters['prop'] == 'imageinfo') {
            return fakeImageInfo();
          }
          return fakeVideoInfo();
        },
      );

      final bundle = await service.mediaBundleFor(articleTitle: 'Apollo 11');
      expect(bundle.videoClips.first.streamUrl.toString(), endsWith('.webm'));
    });
  });
}

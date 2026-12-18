import 'package:collection/collection.dart';
import 'package:html/parser.dart' as parser;

import '../../exceptions/exceptions.dart';
import '../../extensions/helpers_extension.dart';
import '../../retry.dart';
import '../models/initial_data.dart';
import '../models/youtube_page.dart';
import '../youtube_http_client.dart';

///
class ChannelPage extends YoutubePage<_InitialData> {
  ///
  bool get isOk => root!.querySelector('meta[property="og:url"]') != null;

  ///
  String get channelUrl =>
      root!.querySelector('meta[property="og:url"]')?.attributes['content'] ??
      '';

  ///
  String get channelId => channelUrl.substringAfter('channel/');

  ///
  String get channelTitle =>
      root!.querySelector('meta[property="og:title"]')?.attributes['content'] ??
      '';

  ///
  String get channelLogoUrl =>
      root!.querySelector('meta[property="og:image"]')?.attributes['content'] ??
      '';

  String get channelBannerUrl => initialData.bannerUrl ?? '';

  int? get subscribersCount => initialData.subscribersCount;

  ///
  ChannelPage.parse(String raw)
      : super(parser.parse(raw), (root) => _InitialData(root));

  ///
  static Future<ChannelPage> get(YoutubeHttpClient httpClient, String id) {
    final url = 'https://www.youtube.com/channel/$id?hl=en';

    return retry(httpClient, () async {
      final raw = await httpClient.getString(url);
      final result = ChannelPage.parse(raw);

      if (!result.isOk) {
        throw TransientFailureException('Channel page is broken');
      }
      // initialData (banner, subscriber count) is parsed lazily; touch it so
      // a page served without ytInitialData is fetched again here instead of
      // throwing later, outside retry().
      result.initialData;
      return result;
    });
  }

  ///
  static Future<ChannelPage> getByUsername(
    YoutubeHttpClient httpClient,
    String username,
  ) {
    var url = 'https://www.youtube.com/user/$username?hl=en';

    return retry(httpClient, () async {
      try {
        final raw = await httpClient.getString(url);
        final result = ChannelPage.parse(raw);

        if (!result.isOk) {
          throw TransientFailureException('Channel page is broken');
        }
        // initialData (banner, subscriber count) is parsed lazily; touch it
        // so a page served without ytInitialData is fetched again here
        // instead of throwing later, outside retry().
        result.initialData;
        return result;
      } on FatalFailureException catch (e) {
        if (e.statusCode != 404) {
          rethrow;
        }
        url = 'https://www.youtube.com/c/$username?hl=en';
      }
      throw FatalFailureException('', 0);
    });
  }

  ///
  static Future<ChannelPage> getByHandle(
    YoutubeHttpClient httpClient,
    String handle,
  ) {
    final url = 'https://www.youtube.com/$handle?hl=en';

    return retry(httpClient, () async {
      try {
        final raw = await httpClient.getString(url);
        final result = ChannelPage.parse(raw);

        if (!result.isOk) {
          throw TransientFailureException('Channel page is broken');
        }
        // initialData (banner, subscriber count) is parsed lazily; touch it
        // so a page served without ytInitialData is fetched again here
        // instead of throwing later, outside retry().
        result.initialData;
        return result;
      } on FatalFailureException catch (e) {
        if (e.statusCode != 404) {
          rethrow;
        }
      }
      throw FatalFailureException('', 0);
    });
  }
}

class _InitialData extends InitialData {
  _InitialData(super.root);

  /// Text parts of the 2026 `pageHeaderViewModel` metadata rows
  /// (handle, subscriber count, video count), in order; empty on old layouts.
  Iterable<String> _pageHeaderMetadataParts() {
    final rows = root.getJson<List<dynamic>>(
            'header/pageHeaderRenderer/content/pageHeaderViewModel/metadata/contentMetadataViewModel/metadataRows') ??
        const [];
    return rows
        .expand((r) =>
            (r as JsonMap?)?.getJson<List<dynamic>>('metadataParts') ??
            const [])
        .map((p) => (p as JsonMap?)?.getJson<String>('text/content'))
        .nonNulls;
  }

  /// Accessibility labels of the same metadata parts. Since 2026-12 the
  /// visible text is icon-separated numbers ("5.22M2K") and only the label
  /// still says what they are ("5.22 million subscribers, 2K videos").
  Iterable<String> _pageHeaderMetadataLabels() {
    final rows = root.getJson<List<dynamic>>(
            'header/pageHeaderRenderer/content/pageHeaderViewModel/metadata/contentMetadataViewModel/metadataRows') ??
        const [];
    return rows
        .expand((r) =>
            (r as JsonMap?)?.getJson<List<dynamic>>('metadataParts') ??
            const [])
        .map((p) => (p as JsonMap?)?.getJson<String>('accessibilityLabel'))
        .nonNulls;
  }

  int? get subscribersCount {
    final renderer = root.getJson<JsonMap>('header/c4TabbedHeaderRenderer');
    var subText = renderer?.getJson<String>('subscriberCountText/simpleText');
    // As of 2026 the channel header is a pageHeaderViewModel; the count lives
    // in its metadata rows, first as a text part like "5.21M subscribers",
    // since 2026-12 only in the part's accessibility label.
    subText ??= _pageHeaderMetadataParts()
        .firstWhereOrNull((t) => t.contains('subscriber'));
    subText ??= _pageHeaderMetadataLabels()
        .expand((l) => l.split(','))
        .firstWhereOrNull((t) => t.contains('subscriber'));
    if (subText == null) {
      return null;
    }
    return parseSubscriberCount(subText);
  }

  String? get bannerUrl => (root
          .getJson<List<dynamic>>(
            'header/c4TabbedHeaderRenderer/banner/thumbnails',
          )
          ?.first as JsonMap?)
      ?.getT<String>('url');
}

final RegExp _subCountExp = RegExp(
  r'(\d+(?:,\d{3})*(?:\.\d+)?)\s*(K|M|B|thousand|million|billion)?\b',
  caseSensitive: false,
);

/// Parses "5.22M subscribers", "5.22 million subscribers", "15.8K",
/// "1.2 billion" or "1,234 subscribers" (pages are fetched with hl=en, so a
/// comma only groups thousands) into a count. Null when no number.
int? parseSubscriberCount(String text) {
  final match = _subCountExp.firstMatch(text);
  if (match == null) return null;
  final count = double.tryParse(match.group(1)!.replaceAll(',', ''));
  if (count == null) return null;
  final multiplier = switch (match.group(2)?.toLowerCase()) {
    'k' || 'thousand' => 1000,
    'm' || 'million' => 1000000,
    'b' || 'billion' => 1000000000,
    _ => 1,
  };
  return (count * multiplier).round();
}

import 'package:collection/collection.dart';
import 'package:html/parser.dart' as parser;
import 'package:logging/logging.dart';

import '../../channels/channel_video.dart';
import '../../channels/video_type.dart';
import '../../exceptions/exceptions.dart';
import '../../extensions/helpers_extension.dart';
import '../../retry.dart';
import '../../videos/videos.dart';
import '../models/initial_data.dart';
import '../models/youtube_page.dart';
import '../youtube_http_client.dart';

///
class ChannelUploadPage extends YoutubePage<_InitialData> {
  ///
  final String channelId;

  final VideoType type;

  late final List<ChannelVideo> uploads = initialData.uploads;

  /// InitialData
  ChannelUploadPage.id(this.channelId, this.type, super.initialData)
      : super.fromInitialData();

  ///
  Future<ChannelUploadPage?> nextPage(YoutubeHttpClient httpClient) async {
    if (initialData.token.isEmpty) {
      return null;
    }

    final data = await httpClient.sendContinuation('browse', initialData.token);
    return ChannelUploadPage.id(channelId, type, _InitialData(data, type));
  }

  ///
  static Future<ChannelUploadPage> get(
    YoutubeHttpClient httpClient,
    String channelId,
    String sorting,
    VideoType type,
  ) {
    final url =
        'https://www.youtube.com/channel/$channelId/${type.name}?view=0&sort=$sorting&flow=grid';
    return retry(httpClient, () async {
      final raw = await httpClient.getString(url);
      final page = ChannelUploadPage.parse(raw, channelId, type);
      // initialData is parsed lazily; touch it here so a page served without
      // ytInitialData throws inside retry() and is fetched again, instead of
      // throwing later outside it.
      page.initialData;
      return page;
    });
  }

  ///
  ChannelUploadPage.parse(String raw, this.channelId, this.type)
      : super(parser.parse(raw), (root) => _InitialData(root, type));
}

class _InitialData extends InitialData {
  _InitialData(super.root, this.type);

  final VideoType type;

  late final JsonMap? continuationContext = getContinuationContext();

  late final String token = continuationContext?.getT<String>('token') ??
      continuationContext?.getT<String>('continuation') ??
      '';

  late final List<ChannelVideo> uploads = _getUploads();

  List<ChannelVideo> _getUploads() {
    final content = getContentContext();
    if (content.isEmpty) {
      return const <ChannelVideo>[];
    }
    return content.map(_parseContentGuarded).nonNulls.toList();
  }

  static final _logger = Logger('YoutubeExplode.Channel.Uploads');

  // One malformed item must never abort the whole page parse: this is mapped
  // over every item on a channel tab, so an uncaught throw here (a missing
  // videoId on a new item shape, say) empties the whole Videos or Streams
  // list instead of skipping one entry. Same guard as search_page.dart.
  ChannelVideo? _parseContentGuarded(JsonMap? content) {
    try {
      return _parseContent(content);
    } catch (e) {
      _logger.warning('Failed to parse channel upload item, skipping: $e');
      return null;
    }
  }

  List<JsonMap> getContentContext() {
    List<JsonMap>? context;
    if (root.containsKey('contents')) {
      final tabs = root.getJson<List<dynamic>>(
        'contents/twoColumnBrowseResultsRenderer/tabs',
      );
      final selectedTab = tabs
          ?.map((e) => e['tabRenderer'])
          .cast<JsonMap?>()
          .nonNulls
          .firstWhereOrNull((e) => e['selected'] as bool? ?? false);
      // When a channel has no tab of the requested type (e.g. no Streams tab)
      // YouTube serves its home tab instead. That is "no uploads of this
      // type", not a broken page.
      final selectedUrl = selectedTab?.getJson<String>(
              'endpoint/commandMetadata/webCommandMetadata/url') ??
          '';
      if (selectedTab != null && !selectedUrl.endsWith('/${type.name}')) {
        return const [];
      }
      var render = selectedTab?.getJson<JsonMap>('content');

      if (render != null) {
        if (render.containsKey('sectionListRenderer')) {
          final sectionContents = render.getJson<List<dynamic>>(
            'sectionListRenderer/contents',
          );
          final firstSection = sectionContents?.firstOrNull as JsonMap?;
          render = firstSection
              ?.getJson<List<dynamic>>(
                'itemSectionRenderer/contents',
              )
              ?.firstOrNull as JsonMap?;

          if (render?.containsKey('gridRenderer') ?? false) {
            context = render
                ?.getJson<List<dynamic>>('gridRenderer/items')
                ?.cast<JsonMap>();
          } else if (render?.containsKey('messageRenderer') ?? false) {
            // Workaround for no-videos.
            context = const [];
          }
        } else if (render.containsKey('richGridRenderer')) {
          context = render
                  .getJson<List<dynamic>>('richGridRenderer/contents')
                  ?.cast<JsonMap>() ??
              const [];
        }
      }
    }
    if (context == null && root.containsKey('onResponseReceivedActions')) {
      final firstAction = root
          .getJson<List<dynamic>>('onResponseReceivedActions')
          ?.firstOrNull as JsonMap?;
      context = firstAction
          ?.getJson<List<dynamic>>(
              'appendContinuationItemsAction/continuationItems')
          ?.cast<JsonMap>();
    }
    if (context == null) {
      throw FatalFailureException('Failed to get initial data context.', 0);
    }
    return context;
  }

  JsonMap? getContinuationContext() {
    final contentContext = getContentContext();
    final continuationItem = contentContext
        .firstWhereOrNull((e) => e['continuationItemRenderer'] != null);
    final continuationItemRenderer =
        continuationItem?.getJson<JsonMap>('continuationItemRenderer');
    if (continuationItemRenderer != null) {
      final command = continuationItemRenderer.getJson<JsonMap>(
        'continuationEndpoint/continuationCommand',
      );
      if (command != null) {
        return command;
      }
    }
    if (root.containsKey('contents')) {
      final tabs = root.getJson<List<dynamic>>(
        'contents/twoColumnBrowseResultsRenderer/tabs',
      );
      final selectedTab = tabs
          ?.map((e) => e['tabRenderer'])
          .cast<JsonMap>()
          .firstWhereOrNull((e) => e['selected'] as bool? ?? false);
      final sectionContents = selectedTab?.getJson<List<dynamic>>(
        'content/sectionListRenderer/contents',
      );
      final firstSection = sectionContents?.firstOrNull as JsonMap?;
      final firstContentBlock = firstSection
          ?.getJson<List<dynamic>>(
            'itemSectionRenderer/contents',
          )
          ?.firstOrNull as JsonMap?;
      final items =
          firstContentBlock?.getJson<List<dynamic>>('gridRenderer/items');
      final continuationItemFromGrid =
          items?.firstWhereOrNull((e) => e['continuationItemRenderer'] != null)
              as JsonMap?;
      return continuationItemFromGrid?.getJson<JsonMap>(
        'continuationItemRenderer/continuationEndpoint/continuationCommand',
      );
    }
    if (root.containsKey('onResponseReceivedActions')) {
      final firstAction = root
          .getJson<List<dynamic>>('onResponseReceivedActions')
          ?.firstOrNull as JsonMap?;
      final continuationItems = firstAction?.getJson<List<dynamic>>(
        'appendContinuationItemsAction/continuationItems',
      );
      final continuationItemFromAction = continuationItems?.firstWhereOrNull(
          (e) => e['continuationItemRenderer'] != null) as JsonMap?;
      return continuationItemFromAction?.getJson<JsonMap>(
        'continuationItemRenderer/continuationEndpoint/continuationCommand',
      );
    }
    return null;
  }

  ChannelVideo? _parseContent(JsonMap? content) {
    if (content == null) {
      return null;
    }

    Map<String, dynamic>? video;
    bool isLockup = false;
    if (content.containsKey('gridVideoRenderer')) {
      video = content.getJson<JsonMap>('gridVideoRenderer');
    } else if (content.containsKey('richItemRenderer')) {
      video = content.getJson<JsonMap>(
        'richItemRenderer/content/${type.youtubeRenderText}',
      );
      if (video == null && type != VideoType.shorts) {
        video = content
            .getJson<JsonMap>('richItemRenderer/content/lockupViewModel');
        if (video != null &&
            video['contentType'] == 'LOCKUP_CONTENT_TYPE_VIDEO') {
          isLockup = true;
        } else {
          video = null;
        }
      }
      if (type == VideoType.shorts && video != null) {
        return ChannelVideo(
            VideoId(video.getJson<String>(
                'onTap/innertubeCommand/reelWatchEndpoint/videoId')!),
            video.getJson<String>('overlayMetadata/primaryText/content')!,
            Duration.zero,
            video.getJson<String>('thumbnail/sources/0/url') ??
                video.getJson<String>(
                    'thumbnailViewModel/thumbnailViewModel/image/sources/0/url') ??
                '',
            '',
            video
                    .getJson<String>('overlayMetadata/secondaryText/content')
                    .parseInt() ??
                0);
      }
    }

    if (video == null) {
      return null;
    }

    if (isLockup) {
      // As of 2026-06 YouTube serves channel "Videos" grids as lockupViewModel
      // (not videoRenderer). Title/date/duration/views moved; the pre-lockup
      // paths above return empty. Read them from the lockup layout instead.
      const lockupRoot = 'metadata/lockupMetadataViewModel';
      final metadataRows = video.getJson<List<dynamic>>(
            '$lockupRoot/metadata/contentMetadataViewModel/metadataRows',
          ) ??
          const [];

      // Drop members-only uploads. They're publicly listed but unplayable
      // without a paid channel membership, so for an unauthenticated client
      // they're dead entries. Keyed on the locale-independent badge style
      // (badgeText is translated). [App-policy filter — omit for upstream.]
      final isMembersOnly = metadataRows.any((row) =>
          ((row as JsonMap?)?.getJson<List<dynamic>>('badges') ?? const []).any(
              (b) =>
                  (b as JsonMap?)
                      ?.getJson<String>('badgeViewModel/badgeStyle') ==
                  'BADGE_MEMBERS_ONLY'));
      if (isMembersOnly) {
        return null;
      }

      // The metadata row that holds the text parts is usually [views, date].
      // The date part carries an accessibilityLabel; the views part does not —
      // read each by that marker so a missing/reordered part can't swap them.
      final metadataParts = metadataRows
              .map((r) =>
                  (r as JsonMap?)?.getJson<List<dynamic>>('metadataParts'))
              .firstWhereOrNull((p) => p != null) ??
          const [];
      // Date is the LAST metadataPart carrying an accessibilityLabel. Layout is
      // "views • date": views comes first and may or may not be labeled, but the
      // relative date is always labeled and last. (firstWhere would wrongly grab
      // a labeled view count on channels where YouTube labels both.)
      final uploadDate = (metadataParts.lastWhereOrNull(
            (p) => (p as JsonMap?)?['accessibilityLabel'] != null,
          ) as JsonMap?)
              ?.getJson<String>('text/content') ??
          '';
      // Views is best-effort (the first part) and must never throw the parse.
      var views = 0;
      final viewsText = (metadataParts.firstOrNull as JsonMap?)
          ?.getJson<String>('text/content');
      if (viewsText != null) {
        try {
          views = viewsText.parseInt() ?? 0;
        } catch (_) {
          views = 0;
        }
      }
      // The thumbnail badge carries the duration for ended videos and a
      // locale-independent LIVE style for ongoing streams (text is "LIVE").
      final badge = video.getJson<JsonMap>(
          'contentImage/thumbnailViewModel/overlays/0/thumbnailBottomOverlayViewModel/badges/0/thumbnailBadgeViewModel');
      final isLive = badge?.getT<String>('badgeStyle') ==
          'THUMBNAIL_OVERLAY_BADGE_STYLE_LIVE';
      final duration =
          badge?.getT<String>('text')?.toDuration() ?? Duration.zero;
      // Streams tab: neither live nor a finished VOD means an upcoming
      // (scheduled) stream, which is not playable yet.
      if (type == VideoType.streams && !isLive && duration == Duration.zero) {
        return null;
      }
      return ChannelVideo(
        VideoId(video.getJson<String>(
            'rendererContext/commandContext/onTap/innertubeCommand/watchEndpoint/videoId')!),
        video.getJson<String>('$lockupRoot/title/content') ?? '',
        duration,
        video.getJson<String>(
                'contentImage/thumbnailViewModel/image/sources/0/url') ??
            '',
        uploadDate,
        views,
        isLive: isLive,
      );
    }

    return ChannelVideo(
      VideoId(video.getT<String>('videoId')!),
      video.getJson<String>('title/simpleText') ??
          video
              .getJson<List<dynamic>>('title/runs')
              ?.map((e) => (e as Map)['text'])
              .join() ??
          '',
      (video.getJson<List<dynamic>>('thumbnailOverlays')?.firstOrNull
                  as JsonMap?)
              ?.getJson<String>(
                'thumbnailOverlayTimeStatusRenderer/text/simpleText',
              )
              ?.toDuration() ??
          Duration.zero,
      (video.getJson<List<dynamic>>('thumbnail/thumbnails')?.last as JsonMap?)
              ?.getT<String>('url') ??
          '',
      video.getJson<String>('publishedTimeText/simpleText') ?? '',
      video.getJson<String>('viewCountText/simpleText').parseInt() ?? 0,
    );
  }
}

//

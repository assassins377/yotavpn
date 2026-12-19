/// One sing-box binary rule-set published by SagerNet on the `rule-set` branch.
class RuleSetSource {
  const RuleSetSource({
    required this.tag,
    required this.url,
    required this.domains,
    required this.addresses,
  });

  final String tag;
  final String url;

  /// The set matches domain names, so DNS can follow the same tag.
  final bool domains;

  /// The set matches IP addresses. DNS for an unrelated name is not decided here.
  final bool addresses;
}

/// A category the user can enable. Nothing here is turned on by itself.
class RouteCategory {
  const RouteCategory({
    required this.id,
    required this.title,
    required this.description,
    required this.sourceLabel,
    required this.sets,
    this.suffixes = const [],
  });

  final String id;
  final String title;
  final String description;
  final String sourceLabel;
  final List<RuleSetSource> sets;

  /// Extra domain suffixes applied with the sets. Russian sites keep
  /// `.ru` / `.su` / `.рф` even before a database is present in legacy mode.
  final List<String> suffixes;

  bool get hasDomains => suffixes.isNotEmpty || sets.any((set) => set.domains);
}

const ruleSetRu = 'ru';

const _geosite = 'https://raw.githubusercontent.com/SagerNet/sing-geosite/rule-set';
const _geoip = 'https://raw.githubusercontent.com/SagerNet/sing-geoip/rule-set';

RuleSetSource _site(String code) => RuleSetSource(
  tag: 'geosite-$code',
  url: '$_geosite/geosite-$code.srs',
  domains: true,
  addresses: false,
);

/// Categories whose `.srs` files were present on the SagerNet `rule-set` branch.
/// Local networks stay on sing-box `ip_is_private` and are not a download.
final routeCatalog = <RouteCategory>[
  RouteCategory(
    id: ruleSetRu,
    title: 'Российские сайты',
    description: 'Суффиксы .ru, .su и .рф, список доменов category-ru и адреса geoip-ru.',
    sourceLabel: 'SagerNet sing-geosite и sing-geoip, GPL-3.0',
    suffixes: ['ru', 'su', 'xn--p1ai'],
    sets: [
      RuleSetSource(
        tag: 'geosite-ru',
        url: '$_geosite/geosite-category-ru.srs',
        domains: true,
        addresses: false,
      ),
      RuleSetSource(
        tag: 'geoip-ru',
        url: '$_geoip/geoip-ru.srs',
        domains: false,
        addresses: true,
      ),
    ],
  ),
  RouteCategory(
    id: 'youtube',
    title: 'YouTube',
    description: 'Домены YouTube из sing-geosite.',
    sourceLabel: 'SagerNet sing-geosite, GPL-3.0',
    sets: [_site('youtube')],
  ),
  RouteCategory(
    id: 'google',
    title: 'Google',
    description: 'Домены Google из sing-geosite.',
    sourceLabel: 'SagerNet sing-geosite, GPL-3.0',
    sets: [_site('google')],
  ),
  RouteCategory(
    id: 'discord',
    title: 'Discord',
    description: 'Домены Discord из sing-geosite.',
    sourceLabel: 'SagerNet sing-geosite, GPL-3.0',
    sets: [_site('discord')],
  ),
  RouteCategory(
    id: 'telegram',
    title: 'Telegram',
    description: 'Домены Telegram из sing-geosite.',
    sourceLabel: 'SagerNet sing-geosite, GPL-3.0',
    sets: [_site('telegram')],
  ),
  RouteCategory(
    id: 'instagram',
    title: 'Instagram',
    description: 'Домены Instagram из sing-geosite.',
    sourceLabel: 'SagerNet sing-geosite, GPL-3.0',
    sets: [_site('instagram')],
  ),
  RouteCategory(
    id: 'tiktok',
    title: 'TikTok',
    description: 'Домены TikTok из sing-geosite.',
    sourceLabel: 'SagerNet sing-geosite, GPL-3.0',
    sets: [_site('tiktok')],
  ),
  RouteCategory(
    id: 'steam',
    title: 'Steam',
    description: 'Домены Steam из sing-geosite.',
    sourceLabel: 'SagerNet sing-geosite, GPL-3.0',
    sets: [_site('steam')],
  ),
  RouteCategory(
    id: 'microsoft',
    title: 'Microsoft',
    description: 'Домены Microsoft из sing-geosite.',
    sourceLabel: 'SagerNet sing-geosite, GPL-3.0',
    sets: [_site('microsoft')],
  ),
  RouteCategory(
    id: 'apple',
    title: 'Apple',
    description: 'Домены Apple из sing-geosite.',
    sourceLabel: 'SagerNet sing-geosite, GPL-3.0',
    sets: [_site('apple')],
  ),
  RouteCategory(
    id: 'github',
    title: 'GitHub',
    description: 'Домены GitHub из sing-geosite.',
    sourceLabel: 'SagerNet sing-geosite, GPL-3.0',
    sets: [_site('github')],
  ),
  RouteCategory(
    id: 'ads',
    title: 'Реклама',
    description: 'Широкий список рекламных доменов category-ads-all.',
    sourceLabel: 'SagerNet sing-geosite, GPL-3.0',
    sets: [_site('category-ads-all')],
  ),
  RouteCategory(
    id: 'trackers',
    title: 'BitTorrent-трекеры',
    description:
        'Домены публичных BitTorrent-трекеров из category-public-tracker. Это не защита от рекламы и аналитики.',
    sourceLabel: 'SagerNet sing-geosite, GPL-3.0',
    sets: [_site('category-public-tracker')],
  ),
];

const categoryOverlapNote =
    'Списки составлены разными людьми и пересекаются. Свои правила проверяются раньше любого списка. '
    'Точное пересечение двух внешних баз приложение не вычисляет.';

RouteCategory? categoryById(String id) {
  for (final category in routeCatalog) {
    if (category.id == id) return category;
  }
  return null;
}

/// Order of one category among the others.
///
/// This number is not compared with a user-rule priority. User rules and
/// categories are separate levels, so a list of any length stays ahead of
/// every category.
int categoryPriority(String id) {
  final index = routeCatalog.indexWhere((category) => category.id == id);
  return index < 0 ? routeCatalog.length : index;
}

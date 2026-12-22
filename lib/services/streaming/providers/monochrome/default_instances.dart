/// The one Conductor server shipped with Ecilaes.
///
/// Community HiFi proxies were unreliable and are no longer used; forks can
/// still point this setting at their own Conductor-compatible deployment.
const defaultHifiInstances = <String>[
  'https://conductor.monochrome.st',
];

/// The exact legacy list from Ecilaes 0.5.x, replaced once on upgrade.
const legacyHifiInstances = <String>[
  'https://wolf.qqdl.site',
  'https://katze.qqdl.site',
  'https://fuchs.qqdl.site',
  'https://panda.qqdl.site',
  'https://monochrome.tf',
  'https://hifi.monochrome.st',
  'https://api.monochrome.tf',
  'https://geeked.wtf',
  'https://mono.geeked.wtf',
  'https://hifi.geeked.wtf',
];

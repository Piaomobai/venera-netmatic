"""Optional output rules for AI clients of the HTTP gateway.

Everything here is off by default: results are returned exactly as the worker
produced them. A profile only decides which data reaches a client; it never
rewrites tags into other words.
"""
import json
import re
import unicodedata

HIDDEN = '[hidden]'

# Commands that only read data. Read-only tokens may submit only these.
READ_COMMANDS = frozenset({
    'help', 'sources list', 'sources status', 'search', 'multi-search',
    'ranking options', 'ranking get', 'categories list', 'categories options',
    'categories get', 'tags resolve', 'tags search', 'comic get', 'comic chapters',
    'library list', 'favorites list', 'history list', 'jobs list', 'jobs get',
    'library size', 'image-favorites list',
    'network-favorites folders', 'network-favorites list', 'comments list',
    'data status',
    'downloads list', 'downloads status', 'nas list', 'nas library', 'nas lock',
    'nas get', 'webdav get', 'settings list', 'settings get',
    'libraries list',
    'scheduler list', 'scheduler types', 'scheduler history',
    'sources available', 'explore list', 'explore get', 'comic pages',
    'comic image', 'favorites find', 'updates status', 'notify get',
})

# Every other command changes data, contacts a server on the user's behalf or
# runs the worker. A new command must be listed in one of the two sets (checked
# by tool/headless_gateway_test.py), and is refused to read-only tokens until it
# is added above.
WRITE_COMMANDS = frozenset({
    'service serve', 'sources login', 'sources logout', 'sources verify',
    'sources reauth', 'downloads start', 'downloads resume', 'downloads stop',
    'downloads step', 'downloads add', 'downloads run', 'downloads remove',
    'nas test', 'nas unlock', 'nas upload', 'nas download', 'libraries test',
    'libraries add', 'libraries refresh', 'libraries remove', 'webdav up',
    'webdav down', 'data dismiss', 'updatescript all', 'updatesubscribe',
    'scheduler run', 'scheduler rundue', 'scheduler serve', 'scheduler create',
    'scheduler update', 'scheduler enable', 'scheduler disable',
    'scheduler delete', 'sources install', 'sources update', 'sources remove',
    'favorites add', 'favorites remove', 'favorites move',
    'favorites create-folder', 'favorites delete-folder',
    'favorites rename-folder', 'history remove', 'updates mark-read',
    'notify set', 'notify test', 'notify clear',
    'network-favorites add', 'network-favorites remove',
    'network-favorites create-folder', 'network-favorites delete-folder',
    'comments send', 'comments like', 'comments unlike', 'comments vote',
    'comic like', 'comic unlike', 'comic rate',
    'nas add', 'nas update', 'nas remove', 'nas default', 'webdav set',
    'webdav test', 'webdav clear', 'settings set', 'settings reset',
    'history clear', 'library delete', 'library import', 'library restore',
    'library export', 'image-favorites add', 'image-favorites remove',
    'downloads pause', 'downloads unpause', 'downloads move',
})


def restrict_help(data):
    """Make a `help` result describe only what a read-only client may run."""
    if not isinstance(data, dict):
        return data
    if isinstance(data.get('commands'), list):
        data['commands'] = [c for c in data['commands']
                            if c.get('command') in READ_COMMANDS]
    elif data.get('command') not in (None, *READ_COMMANDS):
        data.pop('secrets', None)
        data['allowed'] = False
        data['reason'] = 'This client is read-only.'
    return data

# Keys whose string values are identifiers or URLs and are never redacted.
_ID_KEYS = frozenset({
    'id', 'comicId', 'sourceKey', 'cover', 'url', 'thumbnails', 'searchId',
    'jobId', 'requestId', 'nextCursor', 'cursor', 'state', 'status', 'code',
    'command', 'origin', 'priority', 'kind', 'role', 'pagination', 'subId',
    'favoriteId', 'createdAt', 'updatedAt', 'startedAt', 'queueDeadlineAt',
    'executionDeadlineAt', 'stopReason', 'strategy', 'reason', 'language',
    'uploadTime', 'updateTime', 'lastErrorAt', 'base64', 'mimeType',
    'imageKey', 'listUrl', 'lastCheckTime',
    'commentId', 'replyTo', 'chapter', 'favorited', 'avatar',
})

# Fields kept on every comic when a field whitelist is active.
_ALWAYS_KEPT = frozenset({'id', 'comicId', 'sourceKey', 'hits', 'matchedTags',
                          'fromCombined'})


def normalize_tag(tag):
    return unicodedata.normalize('NFKC', tag).strip().casefold()


def filter_comic_tags(value, hidden_tags, hidden_fragments):
    """Filter comic tag fields in a decoded worker response."""
    def visible(tags, namespace=None):
        kept = []
        for tag in tags:
            if isinstance(tag, str) and _tag_hidden(tag, namespace, hidden_tags,
                                                     hidden_fragments):
                continue
            kept.append(tag)
        return kept

    if isinstance(value, list):
        for entry in value:
            filter_comic_tags(entry, hidden_tags, hidden_fragments)
    elif isinstance(value, dict):
        tags = value.get('tags')
        if isinstance(tags, list):
            value['tags'] = visible(tags)
        elif isinstance(tags, dict):
            value['tags'] = {
                group: visible(tags_in_group, group) if isinstance(tags_in_group, list) else tags_in_group
                for group, tags_in_group in tags.items()
            }
        for key, entry in value.items():
            if key != 'tags':
                filter_comic_tags(entry, hidden_tags, hidden_fragments)


def _tag_hidden(tag, namespace, hidden_tags, hidden_fragments):
    normalized = normalize_tag(tag)
    _, _, unqualified = normalized.partition(':')
    qualified = normalize_tag(f'{namespace}:{tag}') if namespace else normalized
    return (
        normalized in hidden_tags
        or unqualified.strip() in hidden_tags
        or qualified in hidden_tags
        or any(fragment in normalized for fragment in hidden_fragments)
    )


class Profile:
    """Output rules for one client token. All switches default to off."""

    FIELDS = {
        'hideTags': bool, 'hiddenTags': list, 'hiddenTagFragments': list,
        'filterAllFields': bool, 'excludeMatchingComics': bool,
        'blockMatchingQueries': bool, 'comicFields': (list, type(None)),
        'readOnly': bool,
    }

    def __init__(self, name='default', hideTags=False, hiddenTags=(),
                 hiddenTagFragments=(), filterAllFields=False,
                 excludeMatchingComics=False, blockMatchingQueries=False,
                 comicFields=None, readOnly=False):
        self.name = name
        self.hide_tags = hideTags
        self.hidden_tags = frozenset(normalize_tag(t) for t in hiddenTags)
        self.hidden_fragments = frozenset(normalize_tag(t) for t in hiddenTagFragments)
        self.filter_all_fields = filterAllFields
        self.exclude_matching = excludeMatchingComics
        self.block_queries = blockMatchingQueries
        self.comic_fields = None if comicFields is None else frozenset(comicFields)
        self.read_only = readOnly
        terms = sorted(self.hidden_tags | self.hidden_fragments, key=len, reverse=True)
        bare = sorted({t.partition(':')[2].strip() or t for t in terms}, key=len, reverse=True)
        self._pattern = (re.compile('|'.join(re.escape(t) for t in bare), re.IGNORECASE)
                         if bare and self.hide_tags else None)

    @classmethod
    def from_json(cls, name, data):
        if not isinstance(data, dict):
            raise ValueError(f'Profile {name} must be an object')
        unknown = set(data) - set(cls.FIELDS)
        if unknown:
            raise ValueError(f'Profile {name} has unknown keys: {", ".join(sorted(unknown))}')
        for key, kind in cls.FIELDS.items():
            if key in data and not isinstance(data[key], kind):
                raise ValueError(f'Profile {name}: {key} has the wrong type')
        for key in ('hiddenTags', 'hiddenTagFragments', 'comicFields'):
            values = data.get(key) or []
            if any(not isinstance(v, str) or not normalize_tag(v) for v in values):
                raise ValueError(f'Profile {name}: {key} must hold nonempty strings')
        return cls(name, **data)

    @property
    def active(self):
        return bool(self._lists_active or self.comic_fields is not None)

    @property
    def _lists_active(self):
        return self.hide_tags and bool(self.hidden_tags or self.hidden_fragments)

    def text_matches(self, text):
        if not self._lists_active or not isinstance(text, str):
            return False
        normalized = normalize_tag(text)
        if normalized in self.hidden_tags:
            return True
        words = [w for w in re.split(r'[\s,，、;；+]+', normalized) if w]
        if any(w.lstrip('-') in self.hidden_tags for w in words):
            return True
        return any(f in normalized for f in self.hidden_fragments)

    def blocked_argument(self, args):
        """Return the first argument matching the lists, when blocking is on."""
        if not (self.block_queries and self._lists_active):
            return None
        for arg in args:
            if not isinstance(arg, str) or (arg.startswith('--') and '=' not in arg):
                continue
            value = arg.split('=', 1)[1] if arg.startswith('--') else arg
            candidates = [value]
            try:
                decoded = json.loads(value)
                if isinstance(decoded, list):
                    candidates.extend(v for v in decoded if isinstance(v, str))
            except ValueError:
                pass
            for candidate in candidates:
                if self.text_matches(candidate):
                    return candidate
        return None

    def _redact(self, text):
        if self._pattern is None:
            return text
        return self._pattern.sub(HIDDEN, unicodedata.normalize('NFKC', text))

    def _comic_hidden(self, comic):
        tags = comic.get('tags')
        groups = tags.items() if isinstance(tags, dict) else [(None, tags)]
        for namespace, values in groups:
            if isinstance(values, list) and any(
                isinstance(t, str) and _tag_hidden(t, namespace, self.hidden_tags,
                                                   self.hidden_fragments)
                for t in values
            ):
                return True
        return any(self.text_matches(comic.get(k)) for k in ('title', 'subTitle'))

    @staticmethod
    def _is_comic(value):
        return isinstance(value, dict) and 'title' in value and (
            'id' in value or 'comicId' in value)

    def _exclude(self, value):
        """Drop whole comics matching the lists; return how many were removed."""
        removed = 0
        if isinstance(value, dict):
            for key, entry in list(value.items()):
                if isinstance(entry, list) and any(self._is_comic(c) for c in entry):
                    kept = [c for c in entry if not (self._is_comic(c) and self._comic_hidden(c))]
                    count = len(entry) - len(kept)
                    if count:
                        value[key] = kept
                        removed += count
                elif isinstance(entry, (dict, list)):
                    removed += self._exclude(entry)
            if removed and ('items' in value or 'partial' in value):
                value['hiddenCount'] = value.get('hiddenCount', 0) + removed
        elif isinstance(value, list):
            for entry in value:
                removed += self._exclude(entry)
        return removed

    def _drop_catalog(self, value):
        """Remove catalog entries (categories, filter words) matching the lists."""
        if isinstance(value, dict):
            for key, entry in list(value.items()):
                if isinstance(entry, list):
                    value[key] = [
                        e for e in entry
                        if not (isinstance(e, str) and key in ('terms', 'tags', 'categories')
                                and self.text_matches(e))
                        and not (isinstance(e, dict) and not self._is_comic(e) and any(
                            self.text_matches(e.get(k))
                            for k in ('name', 'label', 'input', 'term', 'text', 'category')))
                    ]
                    self._drop_catalog(value[key])
                elif isinstance(entry, dict):
                    self._drop_catalog(entry)
        elif isinstance(value, list):
            for entry in value:
                self._drop_catalog(entry)

    def _redact_all(self, value, key=None):
        if isinstance(value, str):
            return value if key in _ID_KEYS else self._redact(value)
        if isinstance(value, list):
            return [self._redact_all(v, key) for v in value]
        if isinstance(value, dict):
            return {k: self._redact_all(v, k) for k, v in value.items()}
        return value

    def _whitelist(self, value):
        if isinstance(value, list):
            for entry in value:
                self._whitelist(entry)
        elif isinstance(value, dict):
            if self._is_comic(value):
                for key in list(value):
                    if key not in self.comic_fields and key not in _ALWAYS_KEPT:
                        del value[key]
            else:
                for entry in value.values():
                    self._whitelist(entry)

    def apply(self, data, command=None):
        """Apply this profile to the `data` of a successful command result."""
        if not self.active:
            return data
        if self._lists_active:
            if self.exclude_matching:
                if command == 'comic get' and isinstance(data, dict) and self._comic_hidden(data):
                    return {'comicId': data.get('comicId'), 'sourceKey': data.get('sourceKey'),
                            'hidden': True}
                self._exclude(data)
            filter_comic_tags(data, self.hidden_tags, self.hidden_fragments)
            if self.filter_all_fields:
                self._drop_catalog(data)
                data = self._redact_all(data)
        if self.comic_fields is not None:
            if command == 'comic get' and isinstance(data, dict):
                for key in list(data):
                    if key not in self.comic_fields and key not in _ALWAYS_KEPT:
                        del data[key]
            else:
                self._whitelist(data)
        return data

    def apply_request(self, item):
        """Apply to a request record as returned by the worker `get` op."""
        if not isinstance(item, dict):
            return item
        result = item.get('result')
        if self.read_only and item.get('command') == 'help' and isinstance(result, dict):
            restrict_help(result.get('data'))
        if not self.active:
            return item
        if isinstance(result, dict):
            if result.get('status') != 'error' and 'data' in result:
                result['data'] = self.apply(result['data'], item.get('command'))
            if self._lists_active and self.filter_all_fields and isinstance(result.get('message'), str):
                result['message'] = self._redact(result['message'])
        return item


def load_config(path):
    """Read the optional profiles file: {"profiles": {...}, "tokens": [...]}."""
    with open(path, encoding='utf-8-sig') as handle:
        data = json.load(handle)
    try:
        return _parse_config(data)
    except (AttributeError, TypeError) as error:
        # A list or number where an object belongs: the gateway must treat it
        # like any other invalid config and keep the last valid one.
        raise ValueError(f'The config has the wrong shape: {error}') from None


def _parse_config(data):
    if not isinstance(data, dict) or set(data) - {'profiles', 'tokens'}:
        raise ValueError('The config must be an object with profiles and tokens')
    profiles = {}
    for name, value in (data.get('profiles') or {}).items():
        profiles[name] = Profile.from_json(name, value)
    tokens = []
    for entry in data.get('tokens') or []:
        if not isinstance(entry, dict) or set(entry) - {'tokenFile', 'profile'} \
                or not isinstance(entry.get('tokenFile'), str):
            raise ValueError('Each token needs tokenFile and an optional profile')
        profile = entry.get('profile', 'default')
        if profile != 'default' and profile not in profiles:
            raise ValueError(f'Unknown profile {profile}')
        tokens.append((entry['tokenFile'], profile))
    return profiles, tokens

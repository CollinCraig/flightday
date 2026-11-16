#!/usr/bin/env python3
"""Audit public artifacts; print only explicitly approved matches, never rejected values."""
import argparse
import hashlib
import fnmatch
import json
from pathlib import Path
import plistlib
import os
import re
import stat
import zipfile
import struct
import subprocess
import tempfile
from cryptography import x509
from cryptography.x509.oid import NameOID


class ArtifactError(RuntimeError):
    def __init__(self, message, allowed_matches=None):
        super().__init__(message)
        self.allowed_matches = allowed_matches or []


PATTERNS = ('192.168.',)
PLATFORMS = {'ios': 'iPhoneOS', 'tvos': 'AppleTVOS', 'macos': 'MacOSX'}


# D12 identities only. Do not broaden this list from artifact content.
BUNDLE = 'com.collincraig.omarchywall'
IDENTITIES = {BUNDLE + suffix for suffix in ('', '.widgets', '.topshelf', '.watchkitapp', '.watchkitapp.widgets',
    '.captures', '.mac.captures', '.waketests', '.watchkitapp.captures')}
IDENTITIES |= {'group.' + BUNDLE, BUNDLE + '.control.goodnight', BUNDLE + '.control.lights', BUNDLE + '.device'}


def allowed_identities(team_id):
    values = set(IDENTITIES)
    if team_id:
        if not re.fullmatch(r'[A-Z0-9]{10}', team_id):
            raise ArtifactError('Invalid signing team identity')
        values |= {team_id + '.' + value for value in IDENTITIES if '.control.' not in value and value != BUNDLE + '.device'}
    return values


PUBLIC_HACS_URL = 'https://my.home-assistant.io/redirect/hacs_repository/?owner=CollinCraig&repository=flightday-ha&category=integration'
PUBLIC_DEVELOPER = 'Collin Craig'
PRODUCTION_IDS = {BUNDLE + suffix for suffix in ('', '.widgets', '.topshelf', '.watchkitapp', '.watchkitapp.widgets')}
PROFILE_NAMES = {'iOS Team Provisioning Profile: ' + value for value in PRODUCTION_IDS}
PROFILE_NAMES |= {'XC ' + value.replace('.', ' ') for value in PRODUCTION_IDS}


def private_terms_path():
    """Local guard configuration, outside the public Apple source tree."""
    configured = os.environ.get('FLIGHTDAY_PRIVATE_TERMS')
    return Path(configured).expanduser() if configured is not None else Path(__file__).resolve().parents[2] / 'oss/privacy-guard/private-terms.json'


def load_private_terms():
    """Use privacy-guard's version-1 rules format; tests inject a synthetic file."""
    try:
        config = json.loads(private_terms_path().read_text(encoding='utf-8'))
        if config.get('version') != 1 or not isinstance(config.get('rules'), list) or not config['rules']:
            raise ValueError()
        compiled = []
        for rule in config['rules']:
            pattern = rule['pattern']
            flags = rule.get('flags', '')
            if not isinstance(pattern, str) or not pattern.strip() or not isinstance(flags, str) or set(flags) - set('gimsu'):
                raise ValueError()
            options = (re.I if 'i' in flags else 0) | (re.M if 'm' in flags else 0) | (re.S if 's' in flags else 0)
            compiled.append(re.compile(pattern, options))
        return tuple(compiled)
    except (OSError, UnicodeError, ValueError, TypeError, KeyError, AttributeError, re.error):
        raise ArtifactError('Private terms configuration missing, unreadable, empty or invalid; set FLIGHTDAY_PRIVATE_TERMS to the local privacy-guard JSON file') from None


def scan_bytes(data, name='', allowed=frozenset(), matches=None, phrases=(), section='content', private_rules=None):
    private_rules = load_private_terms() if private_rules is None else private_rules
    blocked = False
    for encoding in ('utf-8', 'utf-16-le', 'utf-16-be'):
        text = data.decode(encoding, errors='replace')
        # Exact approved phrases are masked before checking individual marker tokens.
        # URL boundaries prevent allowing the owner in a different/extended URL.
        for phrase in sorted({PUBLIC_HACS_URL, *phrases}, key=len, reverse=True):
            boundary = r"A-Za-z0-9:/?\#\[\]@!$&'()*+,;=%._~-" if phrase == PUBLIC_HACS_URL else r'A-Za-z0-9_.-'
            pattern = re.compile(r'(?<![' + boundary + r'])' + re.escape(phrase) + r'(?![' + boundary + r'])')
            def replace(match):
                if matches is not None:
                    matches.add((name, phrase, section))
                return '\0' * len(match.group())
            text = pattern.sub(replace, text)
        private_text = re.sub(r'[A-Za-z0-9_.-]+', lambda m: '\0' * len(m.group()) if m.group() in allowed else m.group(), text)
        for token in re.finditer(r'[A-Za-z0-9_.-]+', text):
            value = token.group()
            if not any(word in value.lower() for word in (*PATTERNS, PUBLIC_DEVELOPER.split()[0].lower())):
                continue
            if value not in allowed:
                blocked = True
            else:
                private_text = private_text.replace(value, '\0' * len(value))
                if matches is not None:
                    matches.add((name, value, section))
        if any(rule.search(private_text) for rule in private_rules):
            blocked = True
    if blocked:
        raise ArtifactError('Public artifact contains a forbidden household marker; content withheld')


def signature_ranges(data, base=0):
    thin = {b'\xcf\xfa\xed\xfe': ('<', 32), b'\xfe\xed\xfa\xcf': ('>', 32),
            b'\xce\xfa\xed\xfe': ('<', 28), b'\xfe\xed\xfa\xce': ('>', 28)}
    magic = data[:4]
    if magic in thin:
        endian, header = thin[magic]
        ncmds, command_bytes = struct.unpack_from(endian + 'II', data, 16)
        if header + command_bytes > len(data):
            raise ArtifactError('Malformed Mach-O commands')
        cursor = header
        result = []
        for _ in range(ncmds):
            command, size = struct.unpack_from(endian + 'II', data, cursor)
            if size < 8 or cursor + size > header + command_bytes:
                raise ArtifactError('Malformed Mach-O command')
            if command == 0x1d:
                start, length = struct.unpack_from(endian + 'II', data, cursor + 8)
                if start < header + command_bytes or start + length > len(data):
                    raise ArtifactError('Malformed Mach-O code signature')
                result.append((base + start, length))
            cursor += size
        return result
    fat = {b'\xca\xfe\xba\xbe': ('>', False), b'\xbe\xba\xfe\xca': ('<', False),
           b'\xca\xfe\xba\xbf': ('>', True), b'\xbf\xba\xfe\xca': ('<', True)}
    if magic in fat:
        endian, wide = fat[magic]
        count = struct.unpack_from(endian + 'I', data, 4)[0]
        stride = 32 if wide else 20
        if count > 100 or 8 + count * stride > len(data):
            raise ArtifactError('Malformed universal Mach-O')
        result = []
        for i in range(count):
            start, length = struct.unpack_from(endian + ('QQ' if wide else 'II'), data, 8 + i * stride + 8)
            if start + length > len(data):
                raise ArtifactError('Malformed Mach-O architecture')
            result.extend(signature_ranges(data[start:start+length], base + start))
        return result
    return []


def validated_certificate(data, ranges, team_id, source_file):
    # Validate the exact bytes being inspected, not a neighbouring or supplied certificate.
    with tempfile.TemporaryDirectory(prefix='flightday-signature-audit-') as temp:
        if source_file is None or Path(source_file).read_bytes() != data:
            raise ArtifactError('Signing validation requires the original artifact layout')
        binary = Path(source_file)
        target = binary
        if binary.parent.suffix in ('.app', '.appex'):
            info = plistlib.loads((binary.parent / 'Info.plist').read_bytes())
            if info.get('CFBundleExecutable') == binary.name:
                target = binary.parent
        subprocess.run(['codesign', '--verify', '--all-architectures', '--strict', str(target)], capture_output=True, check=True)
        prefix = str(Path(temp) / 'certificate')
        subprocess.run(['codesign', '-d', '--extract-certificates=' + prefix, str(target)], capture_output=True, check=True)
        leaf = Path(prefix + '0').read_bytes()
        certificate = x509.load_der_x509_certificate(leaf)
        names = certificate.subject.get_attributes_for_oid(NameOID.COMMON_NAME)
        organizations = certificate.subject.get_attributes_for_oid(NameOID.ORGANIZATION_NAME)
        units = certificate.subject.get_attributes_for_oid(NameOID.ORGANIZATIONAL_UNIT_NAME)
        if team_id and team_id not in {attribute.value for attribute in units}:
            raise ArtifactError('Signing certificate team mismatch')
        if not any(re.search(r'(?<![A-Za-z])' + re.escape(PUBLIC_DEVELOPER) + r'(?![A-Za-z])', attribute.value) for attribute in [*names, *organizations]):
            raise ArtifactError('Unexpected signing identity')
        if not all(leaf in data[start:start+length] for start, length in ranges):
            raise ArtifactError('Certificate does not match every embedded signature')
        return leaf, {attribute.value for attribute in certificate.subject}


def der_strings(data, base=0, depth=0):
    """Yield primitive DER string value ranges, excluding ASN.1 framing bytes."""
    if depth > 80:
        raise ArtifactError('ASN.1 nesting limit exceeded')
    cursor = 0
    codecs = {12: 'utf-8', 19: 'ascii', 20: 'latin-1', 22: 'ascii', 28: 'utf-32-be', 30: 'utf-16-be'}
    while cursor < len(data):
        tag = data[cursor]; cursor += 1
        if tag & 31 == 31:
            while cursor < len(data) and data[cursor] & 128:
                cursor += 1
            cursor += 1
        if cursor >= len(data):
            raise ArtifactError('Truncated ASN.1 length')
        size = data[cursor]; cursor += 1
        if size & 128:
            width = size & 127
            if not width or width > 8 or cursor + width > len(data):
                raise ArtifactError('Invalid ASN.1 length')
            size = int.from_bytes(data[cursor:cursor+width], 'big'); cursor += width
        end = cursor + size
        if end > len(data):
            raise ArtifactError('Truncated ASN.1 value')
        if tag & 32:
            yield from der_strings(data[cursor:end], base+cursor, depth+1)
        elif tag in codecs:
            codec = codecs[tag]
            yield base+cursor, end-cursor, data[cursor:end].decode(codec), codec
        cursor = end


def prepared_signature(blob, leaf, subject_values, allowed, name, matches):
    masked = bytearray(blob)
    # Only subject fields in the exact extracted signing certificate get the name exemption.
    position = 0
    while True:
        position = blob.find(leaf, position)
        if position < 0:
            break
        for offset, length, value, codec in der_strings(leaf):
            if value not in subject_values:
                continue
            for match in re.finditer(r'(?<![A-Za-z0-9_.-])' + re.escape(PUBLIC_DEVELOPER) + r'(?![A-Za-z0-9_.-])', value):
                start = position + offset + len(value[:match.start()].encode(codec))
                encoded = PUBLIC_DEVELOPER.encode(codec)
                masked[start:start+len(encoded)] = bytes(len(encoded))
                matches.add((name, PUBLIC_DEVELOPER, 'LC_CODE_SIGNATURE CMS certificate subject'))
        position += len(leaf)
    # Decode DER entitlements so their type/length bytes cannot become identity suffixes.
    if len(blob) >= 12 and int.from_bytes(blob[:4], 'big') == 0xfade0cc0:
        count = int.from_bytes(blob[8:12], 'big')
        if count > 100 or 12 + count*8 > len(blob):
            raise ArtifactError('Malformed signature blob table')
        for i in range(count):
            slot, offset = struct.unpack_from('>II', blob, 12+i*8)
            if offset+8 > len(blob):
                raise ArtifactError('Malformed signature blob offset')
            magic, length = struct.unpack_from('>II', blob, offset)
            if offset+length > len(blob):
                raise ArtifactError('Malformed signature blob size')
            if magic == 0xfade0c01:
                # A designated requirement may repeat the verified leaf subject.CN.
                # Match its complete authenticated subject value and length framing.
                for subject in subject_values:
                    if not subject.startswith(('Apple Development: ', 'Apple Distribution: ', 'iPhone Developer: ', 'iPhone Distribution: ', 'Developer ID Application: ')):
                        continue
                    encoded_subject = subject.encode()
                    cursor = offset + 8
                    while True:
                        cursor = blob.find(encoded_subject, cursor, offset+length)
                        if cursor < 0:
                            break
                        if cursor >= 4 and blob[cursor-4:cursor] == len(encoded_subject).to_bytes(4, 'big'):
                            for match in re.finditer(re.escape(PUBLIC_DEVELOPER), subject):
                                start = cursor + len(subject[:match.start()].encode())
                                masked[start:start+len(PUBLIC_DEVELOPER.encode())] = bytes(len(PUBLIC_DEVELOPER.encode()))
                                matches.add((name, PUBLIC_DEVELOPER, 'LC_CODE_SIGNATURE certificate requirement subject.CN'))
                        cursor += len(encoded_subject)
            if magic == 0xfade7172:
                for start, size, value, codec in der_strings(blob[offset+8:offset+length], offset+8):
                    if value in allowed:
                        masked[start:start+size] = bytes(size)
                        matches.add((name, value, 'LC_CODE_SIGNATURE DER entitlements'))
    return bytes(masked)


def profile_phrases(data):
    with tempfile.TemporaryDirectory(prefix='flightday-profile-audit-') as temp:
        file = Path(temp) / 'embedded.mobileprovision'
        file.write_bytes(data)
        file.chmod(0o600)
        decoded = subprocess.run(['security', 'cms', '-D', '-i', str(file)], capture_output=True, check=True).stdout
        profile = plistlib.loads(decoded)
    phrases = []
    for key in ('Name', 'AppIDName'):
        if profile.get(key) in PROFILE_NAMES:
            phrases.append(profile[key])
    if profile.get('TeamName') == PUBLIC_DEVELOPER:
        phrases.append(PUBLIC_DEVELOPER)
    return phrases


def audit_artifact(artifact, platform, build, team_id=None):
    private_rules = load_private_terms()
    path = Path(artifact)
    if not path.exists():
        raise ArtifactError('Public artifact is missing; an actual app, xcarchive or IPA is required')
    digest = hashlib.sha256()
    count = 0
    team_id = team_id or os.environ.get("APPLE_DEVELOPMENT_TEAM", "")
    allowed = allowed_identities(team_id)
    matches = set()
    blocked_files = []

    def inspect(name, data, source_file=None):
        nonlocal count
        try:
            if any(part == '.private' or fnmatch.fnmatch(part, '*.private.*') or fnmatch.fnmatch(part, '*.local.*') for part in Path(name).parts):
                raise ArtifactError('Private/local artifact entry is forbidden')
            scan_bytes(name.encode(), name, allowed, matches, private_rules=private_rules, section='entry name')
            if name.endswith(('.plist', '.xcprivacy')):
                decoded = plistlib.loads(data)
                def check_public_defaults(value):
                    if isinstance(value, dict):
                        for key, child in value.items():
                            if key.startswith('FlightDayDefault') and key.endswith('URL') and child != '':
                                raise ArtifactError('Public FlightDayDefault*URL must be empty; value withheld')
                            check_public_defaults(child)
                    elif isinstance(value, list):
                        for child in value:
                            check_public_defaults(child)
                check_public_defaults(decoded)
                scan_bytes(json.dumps(decoded, default=str).encode(), name, allowed, matches, private_rules=private_rules, section='plist keys/values')
            elif name.endswith('.mobileprovision'):
                scan_bytes(data, name, allowed, matches, private_rules=private_rules, phrases=profile_phrases(data), section='mobileprovision signing metadata')
            else:
                ranges = signature_ranges(data)
                if ranges:
                    outside = bytearray(data)
                    for start, length in ranges:
                        outside[start:start+length] = bytes(length)
                    scan_bytes(bytes(outside), name, allowed, matches, private_rules=private_rules, section='Mach-O outside LC_CODE_SIGNATURE')
                    has_name = any(PUBLIC_DEVELOPER.encode() in data[start:start+length] for start, length in ranges)
                    leaf, subjects = validated_certificate(data, ranges, team_id, source_file) if has_name else (b'', set())
                    for start, length in ranges:
                        blob = data[start:start+length]
                        prepared = prepared_signature(blob, leaf, subjects, allowed, name, matches) if has_name else blob
                        scan_bytes(prepared, name, allowed, matches, private_rules=private_rules, section='LC_CODE_SIGNATURE (validated certificate)')
                else:
                    scan_bytes(data, name, allowed, matches, private_rules=private_rules)
        except (ArtifactError, ValueError, OSError, subprocess.SubprocessError):
            blocked_files.append(name)
        digest.update(name.encode() + b'\0' + hashlib.sha256(data).digest())
        count += 1

    if path.is_file() and path.suffix == '.ipa':
        with zipfile.ZipFile(path) as archive, tempfile.TemporaryDirectory(prefix='flightday-ipa-audit-') as temp:
            entries = sorted(archive.infolist(), key=lambda i: i.filename)
            mains = [i.filename for i in entries if i.filename.startswith('Payload/') and i.filename.endswith('.app/Info.plist') and len(i.filename.split('/')) == 3]
            if len(mains) != 1:
                raise ArtifactError('IPA must have exactly one main application')
            info = plistlib.loads(archive.read(mains[0]))
            for item in entries:
                candidate = Path(temp) / item.filename
                if Path(item.filename).is_absolute() or '..' in Path(item.filename).parts or stat.S_ISLNK(item.external_attr >> 16):
                    raise ArtifactError('Unsafe IPA entry')
                archive.extract(item, temp)
                if not item.is_dir():
                    candidate.chmod((item.external_attr >> 16) & 0o777 or 0o600)
            for item in entries:
                if not item.is_dir():
                    inspect(item.filename, archive.read(item), Path(temp) / item.filename)
    else:
        if path.suffix == '.xcarchive':
            apps = list((path / 'Products/Applications').glob('*.app'))
            if len(apps) != 1:
                raise ArtifactError('Archive must have exactly one main application')
            path = apps[0]
        if path.suffix != '.app' or not path.is_dir():
            raise ArtifactError('Expected an app, xcarchive or IPA')
        info_path = path / ('Contents/Info.plist' if (path / 'Contents/Info.plist').exists() else 'Info.plist')
        info = plistlib.loads(info_path.read_bytes())
        root = path.resolve()
        for item in sorted(path.rglob('*')):
            if item.is_symlink() and not item.resolve().is_relative_to(root):
                raise ArtifactError('Artifact contains an escaping symlink')
            if item.is_file():
                inspect(str(item.relative_to(path)), item.read_bytes(), item)
    reported_matches = [{'file': name, 'section': section, 'string': value} for name, value, section in sorted(matches)]
    if blocked_files:
        raise ArtifactError('Public artifact contains forbidden markers or unreadable content in ' + str(len(blocked_files)) + ' file(s); content withheld', reported_matches)
    if platform == 'ios' and info.get('NSHealthShareUsageDescription') and not info.get('NSHealthUpdateUsageDescription'):
        raise ArtifactError('HealthKit-linked iOS artifact is missing NSHealthUpdateUsageDescription')
    if info.get('CFBundleVersion') != build:
        raise ArtifactError('Artifact build number does not match the selected ASC build')
    if info.get('CFBundleIdentifier') != 'com.collincraig.omarchywall':
        raise ArtifactError('Unexpected artifact app identity')
    if PLATFORMS[platform] not in info.get('CFBundleSupportedPlatforms', []):
        raise ArtifactError('Artifact platform does not match the selected ASC platform')
    return {'sha256': digest.hexdigest(), 'files': count, 'build': build, 'platform': platform,
            'allowed_matches': [{'file': name, 'section': section, 'string': value} for name, value, section in sorted(matches)]}


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--artifact', required=True)
    parser.add_argument('--platform', choices=PLATFORMS, required=True)
    parser.add_argument('--build', required=True)
    args = parser.parse_args()
    try:
        result = audit_artifact(args.artifact, args.platform, args.build)
        for match in result['allowed_matches']:
            print('ALLOWED IDENTITY: ' + json.dumps(match, ensure_ascii=True))
        print(json.dumps({k: v for k, v in result.items() if k != 'allowed_matches'}))
    except ArtifactError as error:
        for match in error.allowed_matches:
            print('ALLOWED IDENTITY: ' + json.dumps(match, ensure_ascii=True))
        parser.exit(1, str(error) + '\n')
    except Exception:
        parser.exit(1, 'Public artifact inspection failed; details withheld\n')

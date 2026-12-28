#!/usr/bin/env python3
import argparse
import hashlib
import json
import multiprocessing as mp
import os
import re
import shutil
import subprocess
import sys
import time
import urllib.error
import urllib.request

AUDIO_EXTS = ('.opus', '.mp3', '.flac', '.m4a', '.ogg', '.wav', '.aac')
USER_AGENT = 'NixOS-Lrclib-Publisher/1.0 (https://github.com/Irgendeinwer/NixOS-Dotfiles)'

TAG_RE = re.compile(
    r'^\[(ti|title|ar|artist|al|album|au|author|by'
    r'|la|lang|language|length|offset|re|ve)\s*:\s*(.*)\]$',
    re.IGNORECASE,
)
LEAD_TS_BLOCK_RE = re.compile(r'^((?:\[\d+:\d{2}(?:\.\d{1,3})?\]\s*)+)(.*)$')
LEAD_TS_RE = re.compile(r'\[(\d+):(\d{2})(?:\.(\d{1,3}))?\]')
INLINE_TS_RE = re.compile(r'<(\d+):(\d{2})(?:\.(\d{1,3}))?>')
VOICE_PREFIX_RE = re.compile(
    r'^(?:v\d+|bg|m|f|d)\s*:\s*(?=<\d+:\d{2}(?:\.\d{1,3})?>)',
    re.IGNORECASE,
)
BG_BLOCK_RE = re.compile(
    r'\[bg\s*:\s*([^\]]*<\d+:\d{2}(?:\.\d{1,3})?>[^\]]*)\]',
    re.IGNORECASE,
)
BG_ONLY_LINE_RE = re.compile(
    r'^(?:\[bg\s*:\s*[^\]]*<\d+:\d{2}(?:\.\d{1,3})?>[^\]]*\]\s*)+$',
    re.IGNORECASE,
)
CONTROL_CHAR_RE = re.compile(r'[\x00-\x08\x0b-\x1f\x7f\x85\u2028\u2029]')


def parse_ts_ms(minutes_str, seconds_str, frac_str=None):
    total_ms = (int(minutes_str) * 60 + int(seconds_str)) * 1000
    if frac_str:
        total_ms += int(frac_str.ljust(3, '0'))
    return total_ms


def format_ts(ms):
    centis = round(max(0, ms) / 10)
    mm, rem = divmod(centis, 6000)
    ss, cc = divmod(rem, 100)
    return f'[{mm:02d}:{ss:02d}.{cc:02d}]'


def parse_offset_ms(offset_str):
    if not offset_str:
        return 0
    try:
        return int(offset_str.strip())
    except ValueError:
        try:
            return round(float(offset_str.strip()))
        except ValueError:
            return 0


def parse_elrc_segment(raw_text, line_ms, delta_ms=0, offset_ms=0):
    text = VOICE_PREFIX_RE.sub('', raw_text)
    matches = list(INLINE_TS_RE.finditer(text))
    if not matches:
        clean = text.strip()
        return clean, None, []

    words = []
    line_end_ms = None
    pending_ws = ''

    prefix = text[:matches[0].start()]
    if prefix.strip():
        words.append({'text': prefix.lstrip(), 'start_ms': max(0, line_ms)})

    for idx, match in enumerate(matches):
        seg_end = matches[idx + 1].start() if idx + 1 < len(matches) else len(text)
        seg = text[match.end():seg_end]
        raw_ts_ms = parse_ts_ms(match.group(1), match.group(2), match.group(3))
        ts_ms = max(0, raw_ts_ms + delta_ms - offset_ms)
        is_last = idx == len(matches) - 1

        if not seg.strip():
            # Empty/whitespace-only token marks the explicit end of the previous word
            if (
                words
                and 'end_ms' not in words[-1]
                and ts_ms >= words[-1]['start_ms']
            ):
                words[-1]['end_ms'] = ts_ms
            if is_last and ts_ms >= line_ms:
                line_end_ms = ts_ms
            elif (
                not is_last
                and seg
                and words
                and not words[-1]['text'].endswith((' ', '\t'))
            ):
                pending_ws = seg
            continue

        if pending_ws:
            if words and not words[-1]['text'].endswith((' ', '\t')):
                words[-1]['text'] += pending_ws
            pending_ws = ''

        if not words or words[-1]['text'].endswith((' ', '\t')):
            seg = seg.lstrip()

        words.append({'text': seg, 'start_ms': ts_ms})

    if not words:
        return '', None, []

    words[-1]['text'] = words[-1]['text'].rstrip()
    plain_text = ''.join(w['text'] for w in words)
    return plain_text, line_end_ms, words


def yaml_quote(value):
    return (
        json.dumps(value, ensure_ascii=False)
        .replace('\x85', '\\u0085')
        .replace('\u2028', '\\u2028')
        .replace('\u2029', '\\u2029')
    )


def build_lyricsfile(
    track_name,
    artist_name,
    album_name,
    duration_ms,
    language,
    synced_lines,
    plain_lyrics,
):
    out = [
        'version: "1.0"',
        'metadata:',
        f'  title: {yaml_quote(track_name)}',
        f'  artist: {yaml_quote(artist_name)}',
    ]
    if album_name:
        out.append(f'  album: {yaml_quote(album_name)}')
    if duration_ms is not None and duration_ms >= 0:
        out.append(f'  duration_ms: {int(duration_ms)}')
    if language and re.fullmatch(r'[a-z]{2}', language.lower()):
        out.append(f'  language: {yaml_quote(language.lower())}')

    if synced_lines:
        out.append('lines:')
        for entry in synced_lines:
            out.append(f'  - text: {yaml_quote(entry["text"])}')
            out.append(f'    start_ms: {entry["start_ms"]}')
            if entry['end_ms'] is not None and entry['end_ms'] >= entry['start_ms']:
                out.append(f'    end_ms: {entry["end_ms"]}')
            if entry['words']:
                out.append('    words:')
                for word in entry['words']:
                    out.append(f'      - text: {yaml_quote(word["text"])}')
                    out.append(f'        start_ms: {word["start_ms"]}')
                    if 'end_ms' in word and word['end_ms'] >= word['start_ms']:
                        out.append(f'        end_ms: {word["end_ms"]}')

    if plain_lyrics:
        normalized_plain = plain_lyrics.replace('\r\n', '\n').replace('\r', '\n')
        if (
            CONTROL_CHAR_RE.search(normalized_plain)
            or normalized_plain[0] in (' ', '\t')
        ):
            out.append(f'plain: {yaml_quote(normalized_plain)}')
        else:
            out.append('plain: |-')
            for pline in normalized_plain.split('\n'):
                out.append(f'  {pline}' if pline else '')

    return '\n'.join(out) + '\n'


def get_audio_info(audio_path):
    if not audio_path or not os.path.exists(audio_path):
        return None, {}
    if not shutil.which('ffprobe'):
        return None, {}

    cmd = [
        'ffprobe',
        '-v', 'quiet',
        '-print_format', 'json',
        '-show_format',
        '-show_streams',
        audio_path,
    ]
    try:
        res = subprocess.run(cmd, capture_output=True, text=True, check=True, timeout=10)
        data = json.loads(res.stdout)

        fmt = data.get('format', {})
        duration_ms = None
        if 'duration' in fmt:
            try:
                val = float(fmt['duration'])
                if val >= 0:
                    duration_ms = round(val * 1000)
            except (ValueError, TypeError):
                pass

        tags = {}
        # Audio stream tags & fallback duration (common in Opus/AAC/M4A)
        for stream in data.get('streams', []):
            if stream.get('codec_type') != 'audio':
                continue
            for k, v in stream.get('tags', {}).items():
                tags[k.lower()] = v
            if duration_ms is None and 'duration' in stream:
                try:
                    val = float(stream['duration'])
                    if val >= 0:
                        duration_ms = round(val * 1000)
                except (ValueError, TypeError):
                    pass

        # Container tags take precedence
        for k, v in fmt.get('tags', {}).items():
            tags[k.lower()] = v

        return duration_ms, tags
    except (
        OSError,
        subprocess.SubprocessError,
        ValueError,
        TypeError,
        OverflowError,
        AttributeError,
    ):
        return None, {}


def parse_lrc(lrc_path):
    if not lrc_path or not os.path.exists(lrc_path):
        return {}, '', '', []

    with open(lrc_path, 'r', encoding='utf-8-sig', errors='replace') as f:
        lines = f.readlines()

    meta = {}
    raw_content_lines = []

    tag_aliases = {
        'title': 'ti',
        'artist': 'ar',
        'album': 'al',
        'author': 'au',
        'lang': 'la',
        'language': 'la',
    }

    # Pass 1: collect metadata first so [offset:] applies regardless of tag position
    for raw_line in lines:
        line = raw_line.strip()
        if not line:
            continue

        m_tag = TAG_RE.match(line)
        if m_tag:
            key = m_tag.group(1).lower()
            key = tag_aliases.get(key, key)
            meta[key] = m_tag.group(2).strip()
            continue

        raw_content_lines.append(line)

    # Positive LRC offset makes lyrics appear sooner; negative delays them.
    offset_ms = parse_offset_ms(meta.get('offset'))
    timed_entries = []

    def append_entry(start_ms, end_ms, plain_text, words):
        ts = format_ts(start_ms)
        # If plain_text is present, add a space after the timestamp.
        # Preserve synced empty lines as a bare timestamp tag [mm:ss.xx]
        synced_line = f'{ts} {plain_text}' if plain_text else ts
        timed_entries.append({
            'start_ms': start_ms,
            'end_ms': end_ms,
            'text': plain_text,
            'words': words,
            'synced_line': synced_line,
        })

    # Pass 2: parse standard LRC and enhanced LRC (ELRC) lines
    for line in raw_content_lines:
        m_lead = LEAD_TS_BLOCK_RE.match(line)
        if m_lead:
            time_tags = [
                parse_ts_ms(m, s, frac)
                for m, s, frac in LEAD_TS_RE.findall(m_lead.group(1))
            ]
            first_raw_ms = time_tags[0]
            raw_lyric_text = m_lead.group(2).strip()
            bg_blocks = [
                m.group(1).strip()
                for m in BG_BLOCK_RE.finditer(raw_lyric_text)
            ]
            main_text = BG_BLOCK_RE.sub('', raw_lyric_text).strip()

            for raw_line_ms in time_tags:
                delta_ms = raw_line_ms - first_raw_ms
                line_ms = max(0, raw_line_ms - offset_ms)
                plain_text, line_end_ms, words = parse_elrc_segment(
                    main_text, line_ms, delta_ms=delta_ms, offset_ms=offset_ms
                )
                if plain_text or not bg_blocks:
                    append_entry(line_ms, line_end_ms, plain_text, words)

                for bg_content in bg_blocks:
                    first_bg_match = INLINE_TS_RE.search(bg_content)
                    if bg_content.startswith('<') and first_bg_match:
                        bg_start_ms = max(
                            0,
                            parse_ts_ms(
                                first_bg_match.group(1),
                                first_bg_match.group(2),
                                first_bg_match.group(3),
                            )
                            + delta_ms
                            - offset_ms,
                        )
                    else:
                        bg_start_ms = line_ms
                    bg_plain, bg_end_ms, bg_words = parse_elrc_segment(
                        bg_content, bg_start_ms, delta_ms=delta_ms, offset_ms=offset_ms
                    )
                    if bg_plain:
                        append_entry(bg_start_ms, bg_end_ms, bg_plain, bg_words)
            continue

        if BG_ONLY_LINE_RE.match(line):
            for bg_match in BG_BLOCK_RE.finditer(line):
                bg_content = bg_match.group(1).strip()
                first_bg_match = INLINE_TS_RE.search(bg_content)
                if not first_bg_match:
                    continue
                bg_start_ms = max(
                    0,
                    parse_ts_ms(
                        first_bg_match.group(1),
                        first_bg_match.group(2),
                        first_bg_match.group(3),
                    )
                    - offset_ms,
                )
                bg_plain, bg_end_ms, bg_words = parse_elrc_segment(
                    bg_content, bg_start_ms, delta_ms=0, offset_ms=offset_ms
                )
                if bg_plain:
                    append_entry(bg_start_ms, bg_end_ms, bg_plain, bg_words)

    timed_entries.sort(key=lambda x: x['start_ms'])

    synced_lyrics = '\n'.join(entry['synced_line'] for entry in timed_entries)

    # Do NOT filter out entry['text'] when empty.
    # Strip leading/trailing empty lines (from intro/outro marks) and collapse multiple blank lines.
    plain_lyrics = '\n'.join(entry['text'] for entry in timed_entries).strip('\n')
    plain_lyrics = re.sub(r'\n{3,}', '\n\n', plain_lyrics)

    return meta, synced_lyrics, plain_lyrics, timed_entries


def parse_duration_ms(dur_str):
    if not dur_str:
        return None
    try:
        parts = dur_str.strip().split(':')
        if len(parts) == 1:
            val = float(parts[0])
        elif len(parts) == 2:
            val = int(parts[0]) * 60 + float(parts[1])
        elif len(parts) == 3:
            val = int(parts[0]) * 3600 + int(parts[1]) * 60 + float(parts[2])
        else:
            return None
        return round(val * 1000) if val >= 0 else None
    except (ValueError, OverflowError):
        return None


def find_file_case_insensitive(dir_name, base_name, valid_exts):
    if not os.path.isdir(dir_name):
        return None
    base_name_lower = base_name.lower()
    valid_exts_lower = [e.lower() for e in valid_exts]
    for f in os.listdir(dir_name):
        f_base, f_ext = os.path.splitext(f)
        if f_base.lower() == base_name_lower and f_ext.lower() in valid_exts_lower:
            return os.path.join(dir_name, f)
    return None


def select_from_list(items, prompt_text):
    if len(items) == 1:
        return items[0]
    if not sys.stdin.isatty():
        sys.exit('[-] Multiple files found, but not running in an interactive terminal (TTY). Please specify the file explicitly.')
    print(f'[?] {prompt_text}')
    for i, f in enumerate(items, 1):
        print(f'    [{i}] {os.path.basename(f)}')
    choice = input('Select a number: ').strip()
    try:
        idx = int(choice) - 1
        if idx < 0 or idx >= len(items):
            raise IndexError()
        return items[idx]
    except (ValueError, IndexError):
        sys.exit('[-] Invalid selection.')


def find_files(target_path, is_instrumental=False):
    if not os.path.exists(target_path):
        sys.exit(f"[-] Path '{target_path}' does not exist!")

    lrc_file = None
    audio_file = None

    if os.path.isfile(target_path):
        ext = os.path.splitext(target_path)[1].lower()
        dir_name = os.path.dirname(target_path) or '.'
        base_name = os.path.splitext(os.path.basename(target_path))[0]

        if ext == '.lrc':
            lrc_file = target_path
            audio_file = find_file_case_insensitive(dir_name, base_name, AUDIO_EXTS)
            if not audio_file:
                # Fallback: if there's only 1 audio file in that folder, use it
                candidates = [os.path.join(dir_name, f) for f in os.listdir(dir_name) if os.path.splitext(f)[1].lower() in AUDIO_EXTS]
                if len(candidates) == 1:
                    audio_file = candidates[0]
        elif ext in AUDIO_EXTS:
            audio_file = target_path
            lrc_file = find_file_case_insensitive(dir_name, base_name, ['.lrc'])
            if not lrc_file and not is_instrumental:
                candidates = [os.path.join(dir_name, f) for f in os.listdir(dir_name) if f.lower().endswith('.lrc')]
                if len(candidates) == 1:
                    lrc_file = candidates[0]
            if not lrc_file and not is_instrumental:
                sys.exit(
                    f"[-] No matching LRC file found for '{target_path}'!\n"
                    f"    (If this is an instrumental track, please use --instrumental)."
                )
        else:
            sys.exit(f'[-] Unsupported file type: {target_path}')

    elif os.path.isdir(target_path):
        lrcs = [
            os.path.join(target_path, f)
            for f in os.listdir(target_path)
            if f.lower().endswith('.lrc')
        ]

        if lrcs:
            lrc_file = select_from_list(lrcs, 'Multiple .lrc files found:')
            base_name = os.path.splitext(os.path.basename(lrc_file))[0]
            audio_file = find_file_case_insensitive(target_path, base_name, AUDIO_EXTS)
            if not audio_file:
                candidates = [os.path.join(target_path, f) for f in os.listdir(target_path) if os.path.splitext(f)[1].lower() in AUDIO_EXTS]
                if len(candidates) == 1:
                    audio_file = candidates[0]
                elif len(candidates) > 1 and sys.stdin.isatty():
                    audio_file = select_from_list(candidates, 'Select matching audio file:')
        else:
            if is_instrumental:
                audios = [
                    os.path.join(target_path, f)
                    for f in os.listdir(target_path)
                    if os.path.splitext(f)[1].lower() in AUDIO_EXTS
                ]
                if not audios:
                    sys.exit(f"[-] No audio file found in '{target_path}' for instrumental track!")
                audio_file = select_from_list(audios, 'Multiple audio files found (instrumental):')
            else:
                sys.exit(
                    f"[-] No .lrc file found in '{target_path}'!\n"
                    f"    (If this is an instrumental track, please use --instrumental)."
                )

    return lrc_file, audio_file


def _pow_worker(prefix_bytes, target_bytes, worker_id, num_workers, batch_size, stop_event, found_nonce):
    stride = num_workers * batch_size
    nonce_start = worker_id * batch_size
    sha256 = hashlib.sha256

    try:
        while not stop_event.is_set():
            batch_end = nonce_start + batch_size
            for nonce in range(nonce_start, batch_end):
                if sha256(prefix_bytes + b'%d' % nonce).digest() <= target_bytes:
                    with found_nonce.get_lock():
                        if found_nonce.value == -1:
                            found_nonce.value = nonce
                    stop_event.set()
                    return
            nonce_start += stride
    except KeyboardInterrupt:
        pass


def solve_challenge(prefix, target_hex):
    target_bytes = bytes.fromhex(target_hex)
    prefix_bytes = prefix.encode('utf-8')
    num_workers = max(1, os.cpu_count() or 4)

    start_time = time.time()
    print(f'[*] Solving Proof-of-Work challenge using {num_workers} workers...', end='', flush=True)

    stop_event = mp.Event()
    found_nonce = mp.Value('q', -1)
    workers = []

    for i in range(num_workers):
        p = mp.Process(
            target=_pow_worker,
            args=(prefix_bytes, target_bytes, i, num_workers, 50000, stop_event, found_nonce),
            daemon=True,
        )
        p.start()
        workers.append(p)

    try:
        while not stop_event.wait(timeout=0.1):
            if not any(p.is_alive() for p in workers):
                break
    except KeyboardInterrupt:
        stop_event.set()
        for p in workers:
            p.terminate()
        sys.exit('\n[-] Aborted by user.')
    finally:
        for p in workers:
            p.join(timeout=0.2)

    nonce = found_nonce.value
    if nonce == -1:
        sys.exit('\n[-] Failed to solve challenge: workers exited without solution.')

    elapsed = time.time() - start_time
    print(f' done! ({elapsed:.2f}s, Nonce: {nonce})')
    return str(nonce)


def main():
    parser = argparse.ArgumentParser(description='Universal LRCLIB Lyrics Uploader')
    parser.add_argument(
        'path',
        nargs='?',
        default='.',
        help='Path to .lrc file, audio file, or directory (default: .)',
    )
    parser.add_argument('-t', '--track', help='Override / specify track title')
    parser.add_argument('-a', '--artist', help='Override / specify artist name')
    parser.add_argument('-b', '--album', help='Override / specify album name')
    parser.add_argument('-d', '--duration', type=int, help='Override duration in seconds')
    parser.add_argument(
        '--instrumental',
        action='store_true',
        help='Explicitly mark track as instrumental without lyrics',
    )
    parser.add_argument('-y', '--yes', action='store_true', help='Skip confirmation prompt')
    parser.add_argument('-n', '--dry-run', action='store_true', help='Display metadata only, do not upload')

    args = parser.parse_args()

    lrc_file, audio_file = find_files(args.path, is_instrumental=args.instrumental)

    if lrc_file:
        print(f"[+] Using LRC:     '{lrc_file}'")
    if audio_file:
        print(f"[+] Found audio:   '{audio_file}'")

    lrc_meta, synced_lyrics, plain_lyrics, synced_lines = parse_lrc(lrc_file)
    audio_duration_ms, audio_tags = get_audio_info(audio_file)

    word_synced_lines = sum(1 for entry in synced_lines if entry['words'])
    total_words = sum(len(entry['words']) for entry in synced_lines)
    has_word_sync = word_synced_lines > 0

    if not synced_lyrics and not plain_lyrics and not args.instrumental:
        sys.exit(
            '[-] ERROR: Neither plain nor synced lyrics could be read!\n'
            '    Upload aborted to avoid marking the track as instrumental on LRCLIB by mistake.\n'
            '    (If it really is an instrumental track, please use --instrumental).'
        )

    ref_file = lrc_file or audio_file
    raw_stem = os.path.splitext(os.path.basename(ref_file))[0] if ref_file else ''
    clean_title = re.sub(r'^\d+[\s._-]+', '', raw_stem).strip()

    track_name = (
        args.track
        or audio_tags.get('title')
        or lrc_meta.get('ti')
        or clean_title
    )
    if not track_name:
        if sys.stdin.isatty():
            track_name = input('[?] No track title found. Enter title: ').strip()
        if not track_name:
            sys.exit('[-] ERROR: Track title unknown. Please specify with -t / --track.')

    artist_name = args.artist or audio_tags.get('artist') or lrc_meta.get('ar')
    if not artist_name:
        if sys.stdin.isatty():
            artist_name = input('[?] No artist found. Enter artist: ').strip()
        if not artist_name:
            sys.exit('[-] ERROR: Artist unknown. Please specify with -a / --artist.')

    album_name = args.album or audio_tags.get('album') or lrc_meta.get('al') or ''

    if args.duration is not None:
        duration = args.duration
        duration_ms = args.duration * 1000
    elif audio_duration_ms is not None:
        duration_ms = audio_duration_ms
        duration = round(audio_duration_ms / 1000)
    else:
        duration_ms = parse_duration_ms(lrc_meta.get('length'))
        duration = round(duration_ms / 1000) if duration_ms is not None else None

    if not duration:
        sys.exit('[-] ERROR: Track duration could not be determined. Please specify with -d / --duration <sec>.')

    offset_ms = parse_offset_ms(lrc_meta.get('offset'))
    if offset_ms:
        print(f'[+] Applied LRC offset: {offset_ms:+d}ms')

    print('\n' + '=' * 45)
    print(f' Track:        {track_name}')
    print(f' Artist:       {artist_name}')
    print(f" Album:        {album_name or '(No album)'}")
    print(f' Duration:     {duration}s')
    if has_word_sync and not args.instrumental:
        print(
            f' Synced:       {len(synced_lines)} lines'
            f' ({word_synced_lines} ELRC, {total_words} words)'
        )
        print(' Format:       Lyricsfile YAML (word-synced)')
    else:
        synced_count = len(synced_lyrics.splitlines()) if synced_lyrics else 0
        print(f' Synced:       {synced_count} lines')
    print(f' Plain:        {len(plain_lyrics.splitlines()) if plain_lyrics else 0} lines')
    print(f' Instrumental: {"Yes" if args.instrumental else "No"}')
    print('=' * 45 + '\n')

    if args.dry_run:
        print('[*] Dry run finished. Nothing uploaded.')
        return

    if not args.yes and sys.stdin.isatty():
        confirm = input('Upload to LRCLIB now? [Y/n]: ').strip().lower()
        if confirm not in ('', 'y', 'yes'):
            print('Aborted.')
            return

    print('[*] Requesting challenge from https://lrclib.net...')
    req = urllib.request.Request(
        'https://lrclib.net/api/request-challenge',
        data=b'',
        headers={'User-Agent': USER_AGENT},
        method='POST',
    )
    try:
        with urllib.request.urlopen(req, timeout=30) as resp:
            challenge = json.loads(resp.read().decode('utf-8'))
    except urllib.error.HTTPError as e:
        err_msg = e.read().decode('utf-8', errors='replace')
        sys.exit(f'[-] Failed to request challenge ({e.code}): {err_msg}')
    except urllib.error.URLError as e:
        sys.exit(f'[-] Failed to request challenge: {e}')

    nonce = solve_challenge(challenge['prefix'], challenge['target'])
    publish_token = f"{challenge['prefix']}:{nonce}"

    payload = {
        'trackName': track_name,
        'artistName': artist_name,
        'albumName': album_name,
        'duration': duration,
        'plainLyrics': '' if args.instrumental else plain_lyrics,
        'syncedLyrics': '' if args.instrumental else synced_lyrics,
    }
    if has_word_sync and not args.instrumental:
        payload['lyricsfile'] = build_lyricsfile(
            track_name=track_name,
            artist_name=artist_name,
            album_name=album_name,
            duration_ms=duration_ms,
            language=lrc_meta.get('la'),
            synced_lines=synced_lines,
            plain_lyrics=plain_lyrics,
        )

    req_pub = urllib.request.Request(
        'https://lrclib.net/api/publish',
        data=json.dumps(payload).encode('utf-8'),
        headers={
            'Content-Type': 'application/json',
            'X-Publish-Token': publish_token,
            'User-Agent': USER_AGENT,
        },
        method='POST',
    )

    try:
        with urllib.request.urlopen(req_pub, timeout=30) as resp:
            if resp.status in (200, 201):
                print('\n[✔] Successfully published to LRCLIB!')
            else:
                print(f'[!] Status: {resp.status}')
    except urllib.error.HTTPError as e:
        err_msg = e.read().decode('utf-8', errors='replace')
        sys.exit(f'[-] API error {e.code}: {err_msg}')
    except urllib.error.URLError as e:
        sys.exit(f'[-] Network error: {e}')


if __name__ == '__main__':
    main()

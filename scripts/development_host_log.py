"""Decode split Swift Testing events only in development host runs.

The input archive stays byte-for-byte intact. A derived event cites both original
lines, including the console diagnostic. It still has to pass the regular parser,
the independent xcresult tree, and the per-invocation receipt checks.
"""
import hashlib
import re

import run_epub_freeze_validation as freeze


_DIAGNOSTIC = re.compile(
    r'20\d\d-\d\d-\d\d \d\d:\d\d:\d\d\.\d{6}\+\d{4} YueJing\[\d+:\d+\] (?:'
    r'Unbalanced calls to begin/end appearance transitions for '
    r'<YueJing\.ReaderViewController: 0x[0-9a-fA-F]+>\.'
    r'|\[Process\] 0x[0-9a-fA-F]+ - GPUProcessProxy::gpuProcessExited: reason=IdleExit'
    r'|\[general\] Failed to terminate process: Error Domain=com\.apple\.extensionKit\.errorDomain '
    r'Code=18 "\(null\)" UserInfo=\{NSUnderlyingError=0x[0-9a-fA-F]+ \{Error '
    r'Domain=RBSServiceErrorDomain Code=1 "Client not entitled" '
    r'UserInfo=\{RBSEntitlement=com\.apple\.runningboard\.terminateprocess, '
    r'NSLocalizedFailureReason=Client not entitled, RBSPermanent=true\}\}\})$')
_START = re.compile(r'◇ Test ([A-Za-z_]\w*)\(\) started\.')
_FINISH = re.compile(r'✔ Test ([A-Za-z_]\w*)\(\) passed after [0-9]+(?:\.[0-9]+)? seconds?\.')


def _join_events(raw, names):
    original = raw.decode('utf-8').splitlines(keepends=True)
    lines = original.copy()
    spans = []
    for index, line in enumerate(original[:-1]):
        if not line.startswith(('◇ Test ', '✔ Test ')):
            continue
        diagnostic = _DIAGNOSTIC.search(line.rstrip('\r\n'))
        if not diagnostic:
            continue
        tail = original[index+1].rstrip('\r\n')
        if not tail:
            continue
        joined = line[:diagnostic.start()] + tail
        for field, pattern in (('starts', _START), ('finishes', _FINISH)):
            match = pattern.fullmatch(joined)
            if match and match[1] in names:
                # Keep every subsequent event on its original line number.
                lines[index:index+2] = [joined + '\n', diagnostic[0] + '\n']
                pair = original[index:index+2]
                spans.append(dict(name=match[1], field=field, line=index+1, end_line=index+2,
                                  raw_lines=pair, diagnostic=diagnostic[0], derived_text=joined,
                                  raw_span_sha256=hashlib.sha256(''.join(pair).encode()).hexdigest()))
                break
    return ''.join(lines).encode(), spans


def parse(group, spec, raw, code, timed_out, *, action):
    try:
        return freeze.parse_log_for_spec(group, spec, raw, code, timed_out, action=action)
    except ValueError as error:
        if (spec['kind'] != 'host' or spec['target'] != 'YueJingHostTests'
                or spec['scheme'] != 'YueJingUI' or action != 'test-without-building'
                or str(error) not in ('Impure/incomplete events', 'Case identity/duration differs')):
            raise
        joined, spans = _join_events(raw, set(spec['cases']))
        if not spans:
            raise
    counts = freeze.parse_log_for_spec(group, spec, joined, code, timed_out, action=action)
    events = counts['events']
    by_name = {c['name']: c for c in events['cases']}
    for span in spans:
        row, = by_name[span['name']][span['field']]
        if row['line'] != span['line'] or row['text'] != span['derived_text']:
            raise ValueError('Cannot attribute the split console event')
        row.update(kind='derived-host-console-interleave', end_line=span['end_line'],
                   warning_retained=True, raw_span_sha256=span['raw_span_sha256'])
    events['host_interleaves'] = spans
    events['raw_sha256'] = counts['log_sha256'] = hashlib.sha256(raw).hexdigest()
    return counts

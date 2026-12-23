#!/usr/bin/env python3
"""Builds the UI mock JSON from the tool servers' data set (WP2), as the Portal API would return it.

Run from this folder: python3 generate.py. Times are resolved against a fixed moment (ANCHOR) so the
mocks and the R0 screenshots never change. Output: health, incidents, incident-details, changes,
change-details. me.json, usage.json and ws-happy.json are written by hand.
"""
import hashlib, json, re
from datetime import datetime, timedelta, timezone
from pathlib import Path

ANCHOR = datetime(2026, 12, 17, 14, 0, 0, tzinfo=timezone.utc)
DATA = Path(__file__).resolve().parents[8] / 'mcp-servers/itsm/sn-common/src/main/resources/itsm-data'
UNITS = {'s': 'seconds', 'm': 'minutes', 'h': 'hours', 'd': 'days'}


def t(v):
    if not v:
        return None
    m = re.fullmatch(r'([+-])(\d+)([smhd])', v)
    if not m:
        return v
    d = timedelta(**{UNITS[m.group(3)]: int(m.group(2))})
    return (ANCHOR - d if m.group(1) == '-' else ANCHOR + d).strftime('%Y-%m-%dT%H:%M:%SZ')


def sys_id(key):
    """Same as DataSet.sysId: Java's UUID.nameUUIDFromBytes("itsm:" + key) as 32 hex characters."""
    h = bytearray(hashlib.md5(('itsm:' + key).encode()).digest())
    h[6] = (h[6] & 0x0f) | 0x30
    h[8] = (h[8] & 0x3f) | 0x80
    return h.hex()


def load(name):
    return json.loads((DATA / name).read_text())


def write(name, obj):
    Path(name).write_text(json.dumps(obj, indent=2) + '\n')


health = [{'name': h['name'], 'status': h['status'], 'since': t(h['since']), 'error_rate': h['error_rate'],
           'cause_change': h.get('cause_change')} for h in load('health.json')]
write('health.json', {'services': health})

incidents = load('incidents.json')
CLOSED = {'resolved', 'closed', 'cancelled'}
open_ = [i for i in incidents if i['state'] not in CLOSED]
open_.sort(key=lambda i: (i['priority'], [-ord(c) for c in t(i['opened_at'])], i['number']))
write('incidents.json', {'incidents': [{
    'number': i['number'], 'short_description': i['short_description'], 'priority': i['priority'],
    'state': i['state'], 'cmdb_ci': i['cmdb_ci'], 'opened_at': t(i['opened_at'])} for i in open_],
    'total': len(open_)})
write('incident-details.json', {i['number']: {
    'number': i['number'], 'sys_id': sys_id(i['key']), 'short_description': i['short_description'],
    'description': i.get('description'), 'priority': i['priority'], 'state': i['state'], 'cmdb_ci': i['cmdb_ci'],
    'opened_at': t(i['opened_at']),
    'work_notes_tail': [{'at': t(w['at']), 'text': w['text']} for w in i.get('work_notes', [])][-5:],
    'related_change': i.get('related_change')} for i in incidents})

changes = load('changes.json')
week = (ANCHOR - timedelta(hours=168)).strftime('%Y-%m-%dT%H:%M:%SZ')
requested = [c for c in changes if c['approval'] == 'requested' and (t(c.get('start_date')) or t(c['requested_at'])) >= week]
write('changes.json', {'changes': [{
    'number': c['number'], 'short_description': c['short_description'], 'type': c['type'], 'state': c['state'],
    'approval': c['approval'], 'cmdb_ci': c['cmdb_ci'], 'start_date': t(c.get('start_date')),
    'requested_at': t(c['requested_at'])} for c in requested]})
write('change-details.json', {c['number']: {
    'number': c['number'], 'sys_id': sys_id(c['key']), 'short_description': c['short_description'],
    'description': c.get('description'), 'type': c['type'], 'state': c['state'], 'approval': c['approval'],
    'cmdb_ci': c['cmdb_ci'], 'start_date': t(c.get('start_date')), 'end_date': t(c.get('end_date')),
    'requested_at': t(c['requested_at']), 'related_incident': c.get('related_incident'),
    'approvals': c.get('approvals', [])} for c in changes})
print('mocks written at anchor', ANCHOR.isoformat())

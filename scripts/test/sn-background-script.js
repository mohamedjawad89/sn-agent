// Test helper: runs a ServiceNow background script (the output of itsm-seed.sh --admin-script) against tables read
// from sn-mock, with a small GlideRecord stand-in (get, getValue, setValue, addQuery, query, next, getUniqueValue,
// update, setWorkflow, autoSysFields) and gs.print. Writes the updates it made, per table, as
// {"<table>": [{"sys_id": ..., "fields": {...}}]} to the file named by the third argument; the test posts them to
// the mock's admin control, in the order made. As an instance with a unique number per table: an update() that would
// give a record a number another record of its table holds is refused (returns null, nothing written); a successful
// one returns the sys_id. Options: DRY=false|true overrides the script's DRY; ALSO_UNTAGGED=<id,...>;
// FAIL_UPDATE_AT=<n> refuses the n-th update() of the run (1-based), as an instance rule might.
// Usage: node sn-background-script.js <script.js> <tables.json> <updates.json>
'use strict';
const fs = require('fs');
const vm = require('vm');
const [script, tablesFile, outFile] = process.argv.slice(2);
const tables = JSON.parse(fs.readFileSync(tablesFile, 'utf8')); // {"<table>": [record, ...]}
const updates = {};
let nUpdates = 0;

class GlideRecord {
  constructor(table) { this.t = table; this.rows = tables[table] || []; this.qs = []; this.res = []; this.i = -1; this.cur = null; }
  get(id) { this.cur = this.rows.find(r => r.sys_id === id) || null; this.pending = {}; return this.cur !== null; }
  addQuery(f, v) { this.qs.push([f, v]); }
  query() { this.res = this.rows.filter(r => this.qs.every(([f, v]) => String(r[f] ?? '') === String(v))); this.i = -1; }
  next() { this.i++; this.cur = this.res[this.i] || null; this.pending = {}; return this.cur !== null; }
  getValue(f) { const v = this.cur[f]; return v === undefined || v === '' ? null : String(v); }
  getUniqueValue() { return this.cur.sys_id; }
  setValue(f, v) { this.pending[f] = String(v); }
  setWorkflow(on) { if (on === false) this.wfOff = true; }
  autoSysFields(on) { if (on === false) this.autoOff = true; }
  update() {
    if (this.t !== 'sys_number_counter' && !(this.wfOff && this.autoOff)) throw new Error('update without setWorkflow(false) and autoSysFields(false)');
    nUpdates++;
    const p = this.pending;
    this.pending = {};
    if (String(nUpdates) === process.env.FAIL_UPDATE_AT) return null;
    if ('number' in p && this.rows.some(r => r !== this.cur && String(r.number ?? '') === p.number)) return null;
    Object.assign(this.cur, p);
    (updates[this.t] = updates[this.t] || []).push({ sys_id: this.cur.sys_id, fields: p });
    return this.cur.sys_id;
  }
}

let src = fs.readFileSync(script, 'utf8');
if (process.env.DRY) src = src.replace(/^var DRY = (true|false);/m, `var DRY = ${process.env.DRY};`);
if (process.env.ALSO_UNTAGGED) src = src.replace(/^var ALSO_UNTAGGED = \[\];/m, `var ALSO_UNTAGGED = ${JSON.stringify(process.env.ALSO_UNTAGGED.split(','))};`);
vm.runInNewContext(src, { GlideRecord, gs: { print: s => console.log(String(s)) }, String, parseInt });
fs.writeFileSync(outFile, JSON.stringify(updates));

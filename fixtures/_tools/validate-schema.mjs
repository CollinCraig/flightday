// Minimal JSON Schema (2020-12 subset) validator for the Flight Day contracts. No dependencies.
// Usage: node validate.mjs <schema.json> <doc.json> [jsonPointerInsideDoc]
import { readFileSync } from 'node:fs';

const [schemaPath, docPath, ptr] = process.argv.slice(2);
const root = JSON.parse(readFileSync(schemaPath, 'utf8'));
let doc = JSON.parse(readFileSync(docPath === '-' ? 0 : docPath, 'utf8'));
if (ptr) for (const k of ptr.split('/').filter(Boolean)) doc = doc[k];

const errors = [];
const typeOf = (v) => (v === null ? 'null' : Array.isArray(v) ? 'array' : Number.isInteger(v) ? 'integer' : typeof v);
function resolve(ref) {
  if (!ref.startsWith('#/')) throw Error('external ref ' + ref);
  return ref.slice(2).split('/').reduce((o, k) => o[k], root);
}
function check(s, v, path) {
  if (s.$ref) return check(resolve(s.$ref), v, path);
  const before = errors.length;
  if (s.type) {
    const types = [].concat(s.type), t = typeOf(v);
    if (!types.includes(t) && !(t === 'integer' && types.includes('number'))) { errors.push(`${path}: type ${t} not in ${types}`); return; }
  }
  if ('const' in s && JSON.stringify(v) !== JSON.stringify(s.const)) errors.push(`${path}: not const ${JSON.stringify(s.const)}`);
  if (s.enum && !s.enum.some((e) => JSON.stringify(e) === JSON.stringify(v))) errors.push(`${path}: ${JSON.stringify(v)} not in enum`);
  if (typeof v === 'string') {
    if (s.pattern && !new RegExp(s.pattern).test(v)) errors.push(`${path}: "${v}" !~ ${s.pattern}`);
    if (s.minLength != null && v.length < s.minLength) errors.push(`${path}: too short`);
    if (s.maxLength != null && v.length > s.maxLength) errors.push(`${path}: too long`);
    if (s.format === 'date' && !/^\d{4}-\d{2}-\d{2}$/.test(v)) errors.push(`${path}: not a date`);
    if (s.format === 'date-time' && isNaN(Date.parse(v))) errors.push(`${path}: not a date-time`);
  }
  if (typeof v === 'number') {
    if (s.minimum != null && v < s.minimum) errors.push(`${path}: < ${s.minimum}`);
    if (s.maximum != null && v > s.maximum) errors.push(`${path}: > ${s.maximum}`);
  }
  if (Array.isArray(v)) {
    if (s.minItems != null && v.length < s.minItems) errors.push(`${path}: fewer than ${s.minItems} items`);
    if (s.uniqueItems && new Set(v.map((x) => JSON.stringify(x))).size !== v.length) errors.push(`${path}: duplicate items`);
    if (s.items) v.forEach((x, i) => check(s.items, x, `${path}/${i}`));
    if (s.contains) {
      const ok = v.some((x) => { const n = errors.length; check(s.contains, x, path); const good = errors.length === n; errors.length = n; return good; });
      if (!ok) errors.push(`${path}: contains not satisfied`);
    }
  }
  if (v && typeof v === 'object' && !Array.isArray(v)) {
    for (const r of s.required || []) if (!(r in v)) errors.push(`${path}: missing ${r}`);
    for (const [k, x] of Object.entries(v)) {
      const pat = s.patternProperties && Object.entries(s.patternProperties).find(([re]) => new RegExp(re).test(k));
      if (s.properties && k in s.properties) check(s.properties[k], x, `${path}/${k}`);
      else if (pat) check(pat[1], x, `${path}/${k}`);
      else if (s.additionalProperties === false) errors.push(`${path}: unexpected ${k}`);
      else if (s.additionalProperties && typeof s.additionalProperties === 'object') check(s.additionalProperties, x, `${path}/${k}`);
    }
  }
  for (const key of ['oneOf', 'anyOf']) if (s[key]) {
    const passing = s[key].filter((sub) => { const n = errors.length; check(sub, v, path); const ok = errors.length === n; errors.length = n; return ok; }).length;
    if (key === 'oneOf' ? passing !== 1 : passing < 1) errors.push(`${path}: ${key} matched ${passing}`);
  }
  if (s.allOf) s.allOf.forEach((sub) => check(sub, v, path));
  return errors.length === before;
}
check(root, doc, '');
if (errors.length) { console.log('INVALID ' + docPath + (ptr ? ' ' + ptr : '')); errors.forEach((e) => console.log('  ' + e)); process.exit(1); }
console.log('valid ' + (docPath === '-' ? 'input document' : docPath) + (ptr ? ' ' + ptr : ''));

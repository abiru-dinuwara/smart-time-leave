// Run with:  npx tsx --test src/lib/csv.test.ts
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { csvCell, toCsv, safeFileName, hours } from './csv'

test('plain values pass through', () => {
  assert.equal(csvCell('Annual leave'), 'Annual leave')
  assert.equal(csvCell(7.5), '7.5')
  assert.equal(csvCell(null), '')
  assert.equal(csvCell(true), 'Yes')
})
test('quotes, commas and new lines are escaped', () => {
  assert.equal(csvCell('a,b'), '"a,b"')
  assert.equal(csvCell('say "hi"'), '"say ""hi"""')
  assert.equal(csvCell('two\nlines'), '"two\nlines"')
})
test('formula injection is neutralised for text but not numbers', () => {
  assert.equal(csvCell('=HYPERLINK("x")'), `"'=HYPERLINK(""x"")"`)
  assert.equal(csvCell('+1'), "'+1")
  assert.equal(csvCell('-cmd'), "'-cmd")
  assert.equal(csvCell('@SUM(A1)'), "'@SUM(A1)")
  assert.equal(csvCell(-3), '-3')
})
test('a document has a BOM, a header row and CRLF line ends', () => {
  const csv = toCsv(['A', 'B'], [[1, 'x'], [2, null]])
  assert.ok(csv.startsWith('﻿A,B\r\n1,x\r\n2,\r\n'))
})
test('file names are made safe', () => {
  assert.equal(safeFileName('payroll 2026/11 "x".csv'), 'payroll_2026_11_x_.csv')
})
test('minutes to hours', () => {
  assert.equal(hours(90), 1.5)
  assert.equal(hours(null), 0)
  assert.equal(hours(20), 0.33)
})

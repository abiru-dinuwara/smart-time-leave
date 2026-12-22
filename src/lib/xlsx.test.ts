// The dependency-free .xlsx writer (update 0023): a valid archive, numbers that stay numbers,
// and text that can never be executed as a formula.
import test from 'node:test'
import assert from 'node:assert/strict'
import { inflateRawSync } from 'node:zlib'
import { colName, safeSheetName, toXlsx, xlsxResponse, xmlEscape, zip } from './xlsx'

/** Read the archive back the way a spreadsheet application does: through the central directory. */
function readZip(buf: Buffer): Map<string, string> {
  const out = new Map<string, string>()
  const eocd = buf.lastIndexOf(Buffer.from([0x50, 0x4b, 0x05, 0x06]))
  assert.ok(eocd > 0, 'end of central directory found')
  const count = buf.readUInt16LE(eocd + 10)
  let p = buf.readUInt32LE(eocd + 16)
  for (let i = 0; i < count; i++) {
    assert.equal(buf.readUInt32LE(p), 0x02014b50)
    const method = buf.readUInt16LE(p + 10)
    const compSize = buf.readUInt32LE(p + 20)
    const nameLen = buf.readUInt16LE(p + 28)
    const extraLen = buf.readUInt16LE(p + 30)
    const commentLen = buf.readUInt16LE(p + 32)
    const local = buf.readUInt32LE(p + 42)
    const name = buf.subarray(p + 46, p + 46 + nameLen).toString('utf8')
    const lNameLen = buf.readUInt16LE(local + 26)
    const lExtraLen = buf.readUInt16LE(local + 28)
    const start = local + 30 + lNameLen + lExtraLen
    const body = buf.subarray(start, start + compSize)
    out.set(name, (method === 8 ? inflateRawSync(body) : body).toString('utf8'))
    p += 46 + nameLen + extraLen + commentLen
  }
  return out
}

test('the file is a complete workbook a spreadsheet application can open', () => {
  const buf = toXlsx(['Name', 'Hours'], [['Ann', 7.5]], 'Payroll')
  assert.equal(buf.subarray(0, 2).toString(), 'PK')
  const parts = readZip(buf)
  assert.deepEqual([...parts.keys()], [
    '[Content_Types].xml', '_rels/.rels', 'xl/workbook.xml',
    'xl/_rels/workbook.xml.rels', 'xl/styles.xml', 'xl/worksheets/sheet1.xml',
  ])
  assert.ok(parts.get('xl/workbook.xml')!.includes('name="Payroll"'))
  const sheet = parts.get('xl/worksheets/sheet1.xml')!
  assert.ok(sheet.includes('<v>7.5</v>'), 'a number is written as a number, so Excel can total it')
  assert.ok(sheet.includes('state="frozen"'), 'the header row stays visible')
  assert.ok(sheet.includes('<autoFilter ref="A1:B2"/>'))
})

test('text that looks like a formula is written as text', () => {
  const sheet = readZip(toXlsx(['A'], [['=1+1'], ['+x'], ['-y'], ['@me'], ['safe']])).get('xl/worksheets/sheet1.xml')!
  for (const s of ["'=1+1", "'+x", "'-y", "'@me"]) assert.ok(sheet.includes(s), s)
  assert.ok(sheet.includes('<t xml:space="preserve">safe</t>'))
})

test('XML special characters and control characters cannot break the file', () => {
  const sheet = readZip(toXlsx(['A & B'], [['<tag>"q"'], ['bad\u0000char']])).get('xl/worksheets/sheet1.xml')!
  assert.ok(sheet.includes('A &amp; B'))
  assert.ok(sheet.includes('&lt;tag&gt;&quot;q&quot;'))
  assert.ok(!sheet.includes('\u0000'))
  assert.equal(xmlEscape('a<b>&"c"'), 'a&lt;b&gt;&amp;&quot;c&quot;')
})

test('empty values, booleans and rubbish numbers are handled', () => {
  const sheet = readZip(toXlsx(['A', 'B', 'C', 'D'], [[null, undefined, true, Number.NaN]])).get('xl/worksheets/sheet1.xml')!
  assert.ok(sheet.includes('<row r="2">'))
  assert.ok(sheet.includes('Yes'))
  assert.ok(!sheet.includes('NaN'))
  // an empty report still produces a valid file with its header row
  const empty = readZip(toXlsx(['Only header'], [])).get('xl/worksheets/sheet1.xml')!
  assert.ok(empty.includes('Only header'))
})

test('column letters and sheet names follow the spreadsheet rules', () => {
  assert.equal(colName(1), 'A')
  assert.equal(colName(26), 'Z')
  assert.equal(colName(27), 'AA')
  assert.equal(colName(52), 'AZ')
  assert.equal(colName(703), 'AAA')
  assert.equal(safeSheetName('Payroll/2026:[Q1]'), 'Payroll 2026 Q1')
  assert.equal(safeSheetName(''), 'Report')
  assert.equal(safeSheetName('x'.repeat(50)).length, 31)
})

test('a large sheet stays well formed and is compressed', () => {
  const rows = Array.from({ length: 3000 }, (_, i) => [`Person ${i}`, i, 'Delivery'])
  const buf = toXlsx(['Name', 'Hours', 'Department'], rows)
  const sheet = readZip(buf).get('xl/worksheets/sheet1.xml')!
  assert.ok(sheet.includes('<row r="3001">'))
  assert.ok(buf.length < 200_000, `compressed to ${buf.length} bytes`)
})

test('the download response names the file safely and is never cached', () => {
  const res = xlsxResponse('Payroll 2026-12 "final".xlsx', toXlsx(['A'], [['b']]))
  assert.equal(res.headers.get('Content-Type'), 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet')
  assert.equal(res.headers.get('Content-Disposition'), 'attachment; filename="Payroll 2026-12 _final_.xlsx"')
  assert.equal(res.headers.get('Cache-Control'), 'no-store, private')
  assert.equal(res.headers.get('X-Content-Type-Options'), 'nosniff')
})

test('the archive is reproducible, so the same report gives the same bytes', () => {
  const a = toXlsx(['A'], [['b']])
  const b = toXlsx(['A'], [['b']])
  assert.ok(a.equals(b))
  assert.ok(zip([{ name: 'a.txt', data: Buffer.from('hello') }]).subarray(0, 2).toString() === 'PK')
})

// CSV building for downloads. Excel-friendly (UTF-8 BOM, CRLF) and safe against
// spreadsheet formula injection: a text cell that starts with = + - @ or a control
// character is prefixed with an apostrophe so Excel shows it as text, never runs it.

export type Cell = string | number | boolean | null | undefined

const FORMULA_START = /^[=+\-@\t\r]/

export function csvCell(v: Cell): string {
  if (v === null || v === undefined) return ''
  if (typeof v === 'number') return Number.isFinite(v) ? String(v) : ''
  if (typeof v === 'boolean') return v ? 'Yes' : 'No'
  let s = String(v)
  if (FORMULA_START.test(s)) s = `'${s}`
  return /[",\r\n]/.test(s) ? `"${s.replace(/"/g, '""')}"` : s
}

export function toCsv(headers: string[], rows: Cell[][]): string {
  const lines = [headers.map(csvCell).join(','), ...rows.map((r) => r.map(csvCell).join(','))]
  return '﻿' + lines.join('\r\n') + '\r\n'
}

/** Only letters, digits, dot, dash and underscore in a download file name. */
export const safeFileName = (s: string) => s.replace(/[^A-Za-z0-9._-]+/g, '_').slice(0, 120)

export function csvResponse(fileName: string, csv: string): Response {
  return new Response(csv, {
    status: 200,
    headers: {
      'Content-Type': 'text/csv; charset=utf-8',
      'Content-Disposition': `attachment; filename="${safeFileName(fileName)}"`,
      'Cache-Control': 'no-store, private',
      'X-Content-Type-Options': 'nosniff',
    },
  })
}

export function textResponse(status: number, message: string): Response {
  return new Response(message, { status, headers: { 'Content-Type': 'text/plain; charset=utf-8', 'Cache-Control': 'no-store' } })
}

/** Minutes → hours with two decimals, as a number (sums correctly in Excel). */
export const hours = (minutes: number | null | undefined) => Math.round(((minutes ?? 0) / 60) * 100) / 100

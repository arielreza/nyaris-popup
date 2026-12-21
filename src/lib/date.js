/**
 * Return local calendar date formatted as YYYY-MM-DD (e.g. "2026-12-21")
 * Uses device local timezone (WIB / UTC+7) instead of UTC to avoid
 * off-by-one-day shifts between 00:00 and 06:59 WIB.
 */
export function getLocalDateString(dateInput = new Date()) {
  const d = dateInput instanceof Date ? dateInput : new Date(dateInput)
  if (isNaN(d.getTime())) return ''
  const year = d.getFullYear()
  const month = String(d.getMonth() + 1).padStart(2, '0')
  const day = String(d.getDate()).padStart(2, '0')
  return `${year}-${month}-${day}`
}

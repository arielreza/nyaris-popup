/**
 * Format a number as Indonesian Rupiah
 * e.g. 150000 -> "Rp 150.000"
 */
export function formatRupiah(amount) {
  if (amount === null || amount === undefined || isNaN(amount)) return 'Rp 0'
  return 'Rp ' + Number(amount).toLocaleString('id-ID')
}

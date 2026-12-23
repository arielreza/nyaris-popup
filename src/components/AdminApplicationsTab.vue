<script setup>
import { ref, computed, watch, onMounted, onUnmounted } from 'vue'
import {
  Search,
  Copy,
  Check,
  X,
  Loader2,
  AlertCircle,
  CheckCircle2,
  MessageSquare,
  ExternalLink,
  UserCheck,
  XCircle,
  BadgeCheck,
  Sparkles,
  CalendarCheck,
  FileText,
} from 'lucide-vue-next'
import { supabase } from '@/lib/supabase.js'

const props = defineProps({
  selectedEvent: {
    type: Object,
    default: null,
  },
  selectedEventId: {
    type: String,
    default: null,
  },
  events: {
    type: Array,
    default: () => [],
  },
  showToast: {
    type: Function,
    required: true,
  },
})

const emit = defineEmits(['approved', 'pending-count-change', 'select-event'])

// ─── State ────────────────────────────────────────────────────────────────────
const applications = ref([])
const loading = ref(false)
const statusFilter = ref('ALL') // 'ALL' | 'PENDING' | 'APPROVED' | 'PAID' | 'REJECTED'
const searchQuery = ref('')
const copiedFormLink = ref(false)
const copiedPortalAppId = ref(null)
const updatingStatusId = ref(null)

let realtimeChannel = null
let fetchSeq = 0

// Approve modal state
const approveModal = ref({
  open: false,
  app: null,
  boothNumber: '',
  venueCutPct: 10,
  eoCutPct: 0,
  adminNotes: '',
  submitting: false,
  error: '',
})

// Post-approval success modal (quick copy portal + send WA)
const approvedSuccessModal = ref({
  open: false,
  brandName: '',
  picName: '',
  whatsapp: '',
  boothNumber: '',
  portalToken: '',
  copied: false,
})

// Reject modal state
const rejectModal = ref({
  open: false,
  app: null,
  adminNotes: '',
  submitting: false,
  error: '',
})

// ─── Helpers ──────────────────────────────────────────────────────────────────
function normalizeWhatsappNumber(rawPhone) {
  if (!rawPhone) return ''
  let cleaned = String(rawPhone).replace(/\D/g, '')
  if (cleaned.startsWith('08')) {
    cleaned = '628' + cleaned.slice(2)
  } else if (cleaned.startsWith('8')) {
    cleaned = '628' + cleaned.slice(1)
  }
  return cleaned
}

function normalizeExternalUrl(rawUrl) {
  if (!rawUrl) return ''
  const trimmed = String(rawUrl).trim()
  if (!trimmed) return ''
  if (/^https?:\/\//i.test(trimmed)) return trimmed
  return 'https://' + trimmed
}

function formatDateTime(iso) {
  if (!iso) return '—'
  const d = new Date(iso)
  if (isNaN(d.getTime())) return '—'
  return d.toLocaleString('id-ID', {
    day: '2-digit',
    month: 'short',
    year: 'numeric',
    hour: '2-digit',
    minute: '2-digit',
  })
}

function getStatusBadgeClass(status) {
  switch (status) {
    case 'PENDING':
      return 'bg-amber-100 text-warning-dark border border-amber-300'
    case 'APPROVED':
      return 'bg-light-secondary-container text-light-primary border border-light-primary/40'
    case 'PAID':
      return 'bg-light-primary text-light-on-primary border border-light-primary'
    case 'REJECTED':
      return 'bg-light-tertiary-container text-light-on-tertiary-container border border-light-tertiary/40'
    default:
      return 'bg-light-surface-container text-light-on-surface-variant border border-light-outline-variant'
  }
}

function getStatusLabel(status) {
  switch (status) {
    case 'PENDING':
      return 'PENDING'
    case 'APPROVED':
      return 'APPROVED'
    case 'PAID':
      return 'PAID (LUNAS)'
    case 'REJECTED':
      return 'REJECTED'
    default:
      return status || '—'
  }
}

// ─── Computed ─────────────────────────────────────────────────────────────────
const statusCounts = computed(() => {
  const counts = { ALL: applications.value.length, PENDING: 0, APPROVED: 0, PAID: 0, REJECTED: 0 }
  for (const app of applications.value) {
    if (counts[app.status] !== undefined) {
      counts[app.status]++
    }
  }
  return counts
})

const filteredApplications = computed(() => {
  const q = searchQuery.value.trim().toLowerCase()
  return applications.value.filter((app) => {
    if (statusFilter.value !== 'ALL' && app.status !== statusFilter.value) {
      return false
    }
    if (q) {
      const hay = [
        app.brand_name,
        app.category,
        app.pic_name,
        app.whatsapp,
        app.instagram,
        app.assigned_booth_number,
      ]
        .filter(Boolean)
        .join(' ')
        .toLowerCase()
      if (!hay.includes(q)) return false
    }
    return true
  })
})

const approveTotalCut = computed(() => {
  return Number(approveModal.value.venueCutPct || 0) + Number(approveModal.value.eoCutPct || 0)
})

const approveTenantTakeHome = computed(() => {
  return Math.max(0, 100 - approveTotalCut.value)
})

const publicFormUrl = computed(() => {
  const base = window.location.origin
  return props.selectedEventId ? `${base}/apply/${props.selectedEventId}` : `${base}/apply`
})

// ─── Data Fetching & Realtime ─────────────────────────────────────────────────
async function fetchApplications(eventId = props.selectedEventId) {
  const seq = ++fetchSeq
  if (!eventId) {
    applications.value = []
    emit('pending-count-change', 0)
    return
  }

  loading.value = true
  try {
    const { data, error } = await supabase
      .from('tenant_applications')
      .select('*, tenants(id, access_token, booth_number)')
      .eq('event_id', eventId)
      .order('created_at', { ascending: false })

    if (seq !== fetchSeq) return
    if (error) {
      props.showToast('error', 'Gagal memuat daftar pendaftar: ' + error.message)
      return
    }
    applications.value = data || []
    const pendingCount = applications.value.filter((a) => a.status === 'PENDING').length
    emit('pending-count-change', pendingCount)
  } catch (err) {
    if (seq === fetchSeq) {
      props.showToast('error', 'Gagal memuat pendaftar: ' + (err?.message || 'Periksa koneksi Anda'))
    }
  } finally {
    if (seq === fetchSeq) {
      loading.value = false
    }
  }
}

function cleanupRealtime() {
  if (realtimeChannel) {
    try {
      supabase.removeChannel(realtimeChannel)
    } catch (_err) {
      // ignore cleanup warnings
    }
    realtimeChannel = null
  }
}

function subscribeRealtime(eventId) {
  cleanupRealtime()
  if (!eventId) return

  const topic = `admin-applications-${eventId}:${Date.now()}_${Math.random().toString(36).slice(2, 6)}`
  realtimeChannel = supabase
    .channel(topic)
    .on(
      'postgres_changes',
      { event: '*', schema: 'public', table: 'tenant_applications', filter: `event_id=eq.${eventId}` },
      () => {
        fetchApplications(eventId)
      }
    )
    .subscribe()
}

watch(
  () => props.selectedEventId,
  (newId) => {
    fetchApplications(newId)
    subscribeRealtime(newId)
  },
  { immediate: true }
)

onMounted(() => {
  if (props.selectedEventId && applications.value.length === 0) {
    fetchApplications(props.selectedEventId)
    subscribeRealtime(props.selectedEventId)
  }
})

onUnmounted(() => {
  cleanupRealtime()
})

// ─── Copy Public Form Link ────────────────────────────────────────────────────
async function copyPublicFormLink() {
  try {
    await navigator.clipboard.writeText(publicFormUrl.value)
    copiedFormLink.value = true
    props.showToast('success', 'Link formulir pendaftaran berhasil disalin!')
    setTimeout(() => {
      copiedFormLink.value = false
    }, 2000)
  } catch (err) {
    props.showToast('error', 'Gagal menyalin link form: ' + (err?.message || 'Izin clipboard ditolak'))
  }
}

// ─── Portal Link & WhatsApp Acceptance Message ───────────────────────────────
function getPortalUrlFromToken(token) {
  if (!token) return ''
  return `${window.location.origin}/tenant/${token}`
}

function buildApprovalWhatsappMessage({ brandName, picName, boothNumber, portalToken }) {
  const ev = props.selectedEvent
  const evName = ev?.name || 'Event Pop-Up'
  const evDates = ev?.event_dates ? ` (${ev.event_dates})` : ''
  const picPart = picName ? ` (PIC: ${picName})` : ''
  const portalUrl = getPortalUrlFromToken(portalToken)

  return [
    `Halo *${brandName}*${picPart}! 🎉`,
    `Selamat! Brand Anda *LOLOS KURASI* sebagai tenant di event *${evName}*${evDates}.`,
    ``,
    `📍 *Nomor Booth:* ${boothNumber || 'Menyusul'}`,
    portalUrl ? `🔗 *Link Portal Live Sales:* ${portalUrl}` : '',
    ``,
    `Silakan simpan link Portal Tenant di atas untuk memantau penjualan dan bagi hasil secara transparan selama acara berlangsung.`,
    `Tim panitia akan menginformasikan detail teknis loading-in & konfirmasi commitment fee melalui chat ini. Sampai jumpa di venue! ✨`,
  ]
    .filter((line) => line !== null && line !== undefined)
    .join('\n')
}

function getApprovalWhatsappUrl({ brandName, picName, whatsapp, boothNumber, portalToken }) {
  const phone = normalizeWhatsappNumber(whatsapp)
  if (!phone) return null
  const msg = buildApprovalWhatsappMessage({ brandName, picName, boothNumber, portalToken })
  return `https://wa.me/${phone}?text=${encodeURIComponent(msg)}`
}

async function copyAppPortalLink(appId, token, brandName) {
  const url = getPortalUrlFromToken(token)
  if (!url) {
    props.showToast('error', 'Link portal belum tersedia untuk tenant ini.')
    return
  }
  try {
    await navigator.clipboard.writeText(url)
    copiedPortalAppId.value = appId
    props.showToast('success', `Link portal untuk ${brandName} berhasil disalin!`)
    setTimeout(() => {
      if (copiedPortalAppId.value === appId) copiedPortalAppId.value = null
    }, 2000)
  } catch (err) {
    props.showToast('error', 'Gagal menyalin link portal: ' + (err?.message || 'Izin clipboard ditolak'))
  }
}

async function copySuccessModalPortalLink() {
  const url = getPortalUrlFromToken(approvedSuccessModal.value.portalToken)
  if (!url) return
  try {
    await navigator.clipboard.writeText(url)
    approvedSuccessModal.value.copied = true
    props.showToast('success', `Link portal untuk ${approvedSuccessModal.value.brandName} berhasil disalin!`)
    setTimeout(() => {
      approvedSuccessModal.value.copied = false
    }, 2000)
  } catch (err) {
    props.showToast('error', 'Gagal menyalin link portal: ' + (err?.message || 'Izin clipboard ditolak'))
  }
}

// ─── Approve Flow (Modal + Atomic RPC) ───────────────────────────────────────
function openApproveModal(app) {
  approveModal.value = {
    open: true,
    app,
    boothNumber: app.assigned_booth_number || '',
    venueCutPct: Number(props.selectedEvent?.venue_share_percent ?? 10),
    eoCutPct: Number(props.selectedEvent?.organizer_share_percent ?? 0),
    adminNotes: app.admin_notes || '',
    submitting: false,
    error: '',
  }
}

function closeApproveModal() {
  approveModal.value.open = false
  approveModal.value.app = null
  approveModal.value.error = ''
}

async function confirmApprove() {
  const modal = approveModal.value
  if (!modal.app || modal.submitting) return
  modal.error = ''

  const booth = modal.boothNumber.trim()
  if (!booth) {
    modal.error = 'Nomor/Kode Booth wajib diisi.'
    return
  }

  const vPct = Number(modal.venueCutPct)
  const eoPct = Number(modal.eoCutPct)
  if (!Number.isFinite(vPct) || !Number.isFinite(eoPct) || vPct < 0 || vPct > 100 || eoPct < 0 || eoPct > 100 || vPct + eoPct > 100) {
    modal.error = 'Persentase Venue % dan Organizer % harus antara 0–100% dengan total maksimal 100%.'
    return
  }

  modal.submitting = true
  try {
    const { data, error } = await supabase.rpc('approve_tenant_application', {
      p_application_id: modal.app.id,
      p_booth_number: booth,
      p_venue_cut_pct: vPct,
      p_eo_cut_pct: eoPct,
      p_admin_notes: modal.adminNotes.trim() || null,
    })

    if (error) {
      modal.error = error.message
      props.showToast('error', error.message)
      return
    }

    const approvedApp = modal.app
    closeApproveModal()

    // Open success modal with quick Portal Link & WhatsApp message
    approvedSuccessModal.value = {
      open: true,
      brandName: approvedApp.brand_name,
      picName: approvedApp.pic_name,
      whatsapp: approvedApp.whatsapp,
      boothNumber: data?.booth_number || booth,
      portalToken: data?.portal_token || '',
      copied: false,
    }

    props.showToast('success', `Brand "${approvedApp.brand_name}" disetujui di Booth ${data?.booth_number || booth}!`)
    await fetchApplications(props.selectedEventId)
    emit('approved', data)
  } catch (err) {
    modal.error = err?.message || 'Gagal menyetujui pendaftaran.'
    props.showToast('error', modal.error)
  } finally {
    modal.submitting = false
  }
}

// ─── Reject Flow ─────────────────────────────────────────────────────────────
function openRejectModal(app) {
  rejectModal.value = {
    open: true,
    app,
    adminNotes: app.admin_notes || '',
    submitting: false,
    error: '',
  }
}

function closeRejectModal() {
  rejectModal.value.open = false
  rejectModal.value.app = null
  rejectModal.value.error = ''
}

async function confirmReject() {
  const modal = rejectModal.value
  if (!modal.app || modal.submitting) return
  modal.submitting = true
  modal.error = ''
  try {
    const { error } = await supabase
      .from('tenant_applications')
      .update({
        status: 'REJECTED',
        admin_notes: modal.adminNotes.trim() || null,
        reviewed_at: new Date().toISOString(),
      })
      .eq('id', modal.app.id)

    if (error) throw error

    props.showToast('success', `Pendaftaran "${modal.app.brand_name}" ditolak.`)
    closeRejectModal()
    await fetchApplications(props.selectedEventId)
  } catch (err) {
    modal.error = err?.message || 'Gagal menolak pendaftaran.'
    props.showToast('error', modal.error)
  } finally {
    modal.submitting = false
  }
}

// ─── Mark Approved -> PAID ───────────────────────────────────────────────────
async function markApplicationPaid(app) {
  if (!app || updatingStatusId.value) return
  updatingStatusId.value = app.id
  try {
    const { error } = await supabase
      .from('tenant_applications')
      .update({
        status: 'PAID',
        reviewed_at: new Date().toISOString(),
      })
      .eq('id', app.id)

    if (error) throw error

    props.showToast('success', `Status "${app.brand_name}" diperbarui menjadi PAID (Lunas).`)
    await fetchApplications(props.selectedEventId)
  } catch (err) {
    props.showToast('error', 'Gagal menandai lunas: ' + (err?.message || 'Terjadi kesalahan'))
  } finally {
    updatingStatusId.value = null
  }
}
</script>

<template>
  <div class="flex flex-col gap-gutter-lg">
    <!-- ── Page Header & Copy Form Link CTA ────────────────────────────── -->
    <header class="flex flex-wrap items-start justify-between gap-gutter-lg max-w-full">
      <div class="min-w-0 max-w-full">
        <h1 class="font-headline text-headline-lg text-light-on-surface">Pendaftaran Tenant</h1>
        <p class="font-body text-body-md text-light-on-surface-variant mt-gutter-xs">
          Kurasi calon tenant yang mendaftar melalui formulir publik, tentukan booth &amp; bagi hasil, lalu kirim link portal.
        </p>
      </div>

      <div class="flex flex-wrap items-center gap-2 shrink-0 max-w-full">
        <!-- Mobile/Tablet Event Switcher -->
        <div v-if="events.length > 0" class="relative inline-flex items-center max-w-full lg:hidden">
          <span class="material-symbols-outlined text-[18px] text-light-primary absolute left-3 pointer-events-none" style="font-variation-settings: 'FILL' 1;" aria-hidden="true">festival</span>
          <select
            :value="selectedEventId"
            @change="emit('select-event', $event.target.value)"
            aria-label="Pilih Event"
            class="appearance-none pl-9 pr-8 py-2 rounded-md bg-light-secondary-container text-light-on-secondary-container border border-light-primary font-label text-label-md hover:bg-light-surface-variant transition-colors cursor-pointer focus:outline-none focus:ring-2 focus:ring-light-primary max-w-[240px] sm:max-w-xs truncate"
          >
            <option value="" disabled>-- Pilih Event --</option>
            <option v-for="ev in events" :key="ev.id" :value="ev.id">
              {{ ev.name }}
            </option>
          </select>
          <span class="material-symbols-outlined text-[18px] text-light-on-secondary-container absolute right-2.5 pointer-events-none" aria-hidden="true">expand_more</span>
        </div>

        <!-- Salin Link Form Button -->
        <button
          type="button"
          @click="copyPublicFormLink"
          :class="copiedFormLink
            ? 'bg-light-secondary-container text-light-primary border border-light-primary'
            : 'bg-light-primary text-light-on-primary hover:bg-light-primary-container border border-light-primary'"
          class="inline-flex items-center gap-gutter-xs px-gutter-md py-2 rounded-md font-label text-label-md font-bold transition-colors cursor-pointer shadow-sm shrink-0"
          :title="`Salin link formulir publik: ${publicFormUrl}`"
        >
          <Check v-if="copiedFormLink" class="w-4 h-4" />
          <Copy v-else class="w-4 h-4" />
          <span>{{ copiedFormLink ? 'Link Tersalin!' : 'Salin Link Form' }}</span>
        </button>

        <!-- Buka Form Preview -->
        <a
          :href="publicFormUrl"
          target="_blank"
          rel="noopener noreferrer"
          class="inline-flex items-center gap-1.5 px-3 py-2 rounded-md bg-light-surface-container-lowest border border-light-outline-variant text-light-on-surface hover:bg-light-surface-container-low font-label text-label-md font-semibold transition-colors cursor-pointer shrink-0"
          title="Buka halaman formulir publik di tab baru"
        >
          <ExternalLink class="w-4 h-4 text-light-primary" />
          <span class="hidden sm:inline">Preview Form</span>
        </a>
      </div>
    </header>

    <!-- ── No Event Selected Placeholder ───────────────────────────────── -->
    <div
      v-if="!selectedEventId"
      class="rounded-lg bg-light-surface-container-lowest border border-light-outline-variant p-12 text-center space-y-3"
    >
      <CalendarCheck class="w-10 h-10 text-light-on-surface-variant mx-auto" />
      <p class="font-headline text-title-md font-bold text-light-on-surface">Pilih Event Terlebih Dahulu</p>
      <p class="font-body text-body-sm text-light-on-surface-variant">
        Pilih event di sidebar kiri untuk melihat dan mengkurasi pendaftaran tenant pada event tersebut.
      </p>
    </div>

    <template v-else>
      <!-- ── Filter & Search Bar ─────────────────────────────────────────── -->
      <section class="p-gutter-lg rounded-lg bg-light-surface-container-lowest border border-light-outline-variant flex flex-col gap-gutter-md">
        <div class="flex flex-wrap items-center justify-between gap-gutter-md">
          <div class="relative flex items-center flex-1 min-w-0 sm:min-w-[260px] max-w-xl">
            <Search class="w-4 h-4 text-light-on-surface-variant absolute left-gutter-md pointer-events-none" />
            <input
              v-model="searchQuery"
              type="search"
              placeholder="Cari nama brand, PIC, Instagram, atau nomor WA..."
              class="w-full pl-9 pr-gutter-md py-gutter-sm rounded-md bg-light-surface-container-low border border-light-outline-variant text-body-md font-body text-light-on-surface placeholder:text-light-on-surface-variant focus:border-light-primary focus:ring-2 focus:ring-light-primary focus:outline-none"
            />
          </div>

          <span class="inline-flex items-center gap-1.5 px-gutter-md py-gutter-xs rounded-full bg-light-secondary-container text-light-on-secondary-container shrink-0 font-mono text-label-md font-bold tabular-nums">
            <Sparkles class="w-4 h-4 text-light-primary" />
            {{ statusCounts.PENDING }} Menunggu Kurasi
          </span>
        </div>

        <!-- Status Filter Pills -->
        <div class="flex items-center gap-2 overflow-x-auto pb-1 lg:flex-wrap lg:overflow-visible lg:pb-0" role="group" aria-label="Filter status pendaftaran">
          <button
            v-for="st in [
              { key: 'ALL', label: 'Semua' },
              { key: 'PENDING', label: 'Pending' },
              { key: 'APPROVED', label: 'Approved' },
              { key: 'PAID', label: 'Paid (Lunas)' },
              { key: 'REJECTED', label: 'Rejected' },
            ]"
            :key="st.key"
            type="button"
            @click="statusFilter = st.key"
            :class="[
              'px-gutter-md py-gutter-xs rounded-full font-label text-label-md transition-colors cursor-pointer flex items-center gap-1.5 shrink-0',
              statusFilter === st.key
                ? 'bg-light-primary text-light-on-primary font-bold shadow-sm'
                : 'bg-light-surface-container-lowest border border-light-outline-variant text-light-on-surface-variant hover:bg-light-surface-container-low'
            ]"
          >
            <span>{{ st.label }}</span>
            <span
              :class="[
                'px-1.5 py-0.5 rounded-full text-[10px] font-bold font-mono tabular-nums',
                statusFilter === st.key
                  ? 'bg-white/20 text-white'
                  : 'bg-light-surface-container text-light-on-surface-variant'
              ]"
            >
              {{ statusCounts[st.key] }}
            </span>
          </button>
        </div>
      </section>

      <!-- ── Applications Content ────────────────────────────────────────── -->
      <div v-if="loading" class="rounded-lg bg-light-surface-container-lowest border border-light-outline-variant p-12 flex justify-center items-center">
        <Loader2 class="w-8 h-8 text-light-primary animate-spin" />
      </div>

      <div
        v-else-if="filteredApplications.length === 0"
        class="rounded-lg bg-light-surface-container-lowest border border-light-outline-variant p-12 text-center space-y-3"
      >
        <FileText class="w-10 h-10 text-light-on-surface-variant mx-auto opacity-50" />
        <p class="font-headline text-title-md font-bold text-light-on-surface">
          {{ applications.length === 0 ? 'Belum ada pendaftar untuk event ini' : 'Tidak ada pendaftar yang cocok' }}
        </p>
        <p class="font-body text-body-sm text-light-on-surface-variant max-w-md mx-auto">
          {{ applications.length === 0
            ? 'Bagikan link formulir pendaftaran ke bio Instagram atau WhatsApp agar calon tenant bisa mendaftar langsung.'
            : 'Coba ubah kata kunci pencarian atau filter status di atas.' }}
        </p>
        <button
          v-if="applications.length === 0"
          type="button"
          @click="copyPublicFormLink"
          class="inline-flex items-center gap-1.5 px-4 py-2 rounded-md bg-light-primary text-light-on-primary font-label text-label-md font-bold hover:bg-light-primary-container transition-colors cursor-pointer"
        >
          <Copy class="w-4 h-4" />
          <span>Salin Link Form Pendaftaran</span>
        </button>
      </div>

      <!-- Application Cards List -->
      <div v-else class="grid grid-cols-1 gap-gutter-md">
        <article
          v-for="app in filteredApplications"
          :key="app.id"
          class="p-gutter-lg rounded-lg bg-light-surface-container-lowest border border-light-outline-variant flex flex-col gap-gutter-md shadow-sm"
        >
          <!-- Top Header: Brand, Category, Status, Date -->
          <div class="flex flex-wrap items-start justify-between gap-gutter-sm">
            <div class="flex items-start gap-gutter-sm min-w-0">
              <div class="w-10 h-10 rounded-md bg-light-secondary-container text-light-primary font-headline font-bold text-base flex items-center justify-center shrink-0">
                {{ app.brand_name ? app.brand_name.charAt(0).toUpperCase() : 'B' }}
              </div>
              <div class="min-w-0">
                <div class="flex items-center gap-2 flex-wrap">
                  <h2 class="font-title text-title-md font-bold text-light-on-surface truncate">
                    {{ app.brand_name }}
                  </h2>
                  <span class="px-2 py-0.5 rounded-full bg-light-surface-container text-light-on-surface-variant font-label text-[11px] font-semibold">
                    {{ app.category }}
                  </span>
                  <span
                    v-if="app.assigned_booth_number"
                    class="px-2 py-0.5 rounded-sm bg-light-primary text-light-on-primary font-mono text-[11px] font-bold tabular-nums"
                  >
                    Booth {{ app.assigned_booth_number }}
                  </span>
                </div>
                <div class="flex items-center gap-2 flex-wrap mt-0.5 text-xs text-light-on-surface-variant">
                  <a
                    v-if="app.instagram"
                    :href="'https://instagram.com/' + encodeURIComponent(app.instagram.replace(/^@/, ''))"
                    target="_blank"
                    rel="noopener noreferrer"
                    class="text-light-primary hover:underline font-medium"
                  >
                    @{{ app.instagram.replace(/^@/, '') }}
                  </a>
                  <span v-if="app.instagram">•</span>
                  <span class="font-mono tabular-nums">Daftar: {{ formatDateTime(app.created_at) }}</span>
                </div>
              </div>
            </div>

            <span
              :class="getStatusBadgeClass(app.status)"
              class="shrink-0 inline-flex items-center gap-1 px-2.5 py-1 rounded-full font-label text-[11px] font-bold uppercase tracking-wide"
            >
              {{ getStatusLabel(app.status) }}
            </span>
          </div>

          <!-- Info Grid: PIC/WA, Portfolio, Bank, Special Needs -->
          <div class="grid grid-cols-1 md:grid-cols-2 gap-3 p-3.5 rounded-md bg-light-surface-container-low border border-light-outline-variant/60 text-xs">
            <!-- PIC & WA -->
            <div class="flex items-center justify-between gap-2">
              <div class="min-w-0">
                <span class="font-label text-[11px] text-light-on-surface-variant uppercase block">PIC &amp; WhatsApp</span>
                <p class="font-label font-semibold text-light-on-surface truncate">
                  {{ app.pic_name }}
                  <span class="font-mono font-normal text-light-on-surface-variant tabular-nums">• {{ app.whatsapp }}</span>
                </p>
              </div>
              <a
                v-if="normalizeWhatsappNumber(app.whatsapp)"
                :href="'https://wa.me/' + normalizeWhatsappNumber(app.whatsapp)"
                target="_blank"
                rel="noopener noreferrer"
                class="shrink-0 inline-flex items-center gap-1 px-2.5 py-1.5 rounded-sm bg-light-secondary-container text-light-primary hover:bg-light-primary hover:text-light-on-primary font-label text-xs font-semibold transition-colors"
                :aria-label="'Chat WhatsApp ' + app.pic_name"
              >
                <MessageSquare class="w-3.5 h-3.5" />
                <span>Chat WA</span>
              </a>
            </div>

            <!-- Portfolio URL -->
            <div class="min-w-0">
              <span class="font-label text-[11px] text-light-on-surface-variant uppercase block">Portofolio / Katalog</span>
              <a
                v-if="app.portfolio_url"
                :href="normalizeExternalUrl(app.portfolio_url)"
                target="_blank"
                rel="noopener noreferrer"
                class="inline-flex items-center gap-1 text-light-primary hover:underline font-medium truncate max-w-full"
              >
                <span class="truncate">{{ app.portfolio_url }}</span>
                <ExternalLink class="w-3 h-3 shrink-0" />
              </a>
              <span v-else class="text-light-on-surface-variant italic">Tidak dilampirkan</span>
            </div>

            <!-- Bank Info (if provided) -->
            <div v-if="app.bank_info" class="min-w-0">
              <span class="font-label text-[11px] text-light-on-surface-variant uppercase block">Rekening Pencairan</span>
              <span class="font-mono font-semibold text-light-on-surface tabular-nums break-all">{{ app.bank_info }}</span>
            </div>

            <!-- Special Needs -->
            <div v-if="app.special_needs" class="min-w-0 md:col-span-2">
              <span class="font-label text-[11px] text-light-on-surface-variant uppercase block">Kebutuhan Khusus</span>
              <p class="font-body text-light-on-surface leading-relaxed mt-0.5">{{ app.special_needs }}</p>
            </div>

            <!-- Admin Notes -->
            <div v-if="app.admin_notes" class="min-w-0 md:col-span-2 pt-2 border-t border-light-outline-variant/60">
              <span class="font-label text-[11px] text-light-on-surface-variant uppercase block">Catatan Admin</span>
              <p class="font-body text-light-on-surface italic mt-0.5">{{ app.admin_notes }}</p>
            </div>
          </div>

          <!-- Action Bar by Status -->
          <div class="flex flex-wrap items-center justify-end gap-2 pt-1">
            <!-- PENDING Actions -->
            <template v-if="app.status === 'PENDING'">
              <button
                type="button"
                @click="openRejectModal(app)"
                class="inline-flex items-center gap-1.5 px-3.5 py-2 rounded-md bg-light-surface-container-lowest border border-light-outline-variant text-light-tertiary hover:bg-light-tertiary-container hover:text-light-on-tertiary-container font-label text-xs font-semibold transition-colors cursor-pointer"
              >
                <XCircle class="w-4 h-4" />
                <span>Tolak</span>
              </button>
              <button
                type="button"
                @click="openApproveModal(app)"
                class="inline-flex items-center gap-1.5 px-4 py-2 rounded-md bg-light-primary hover:bg-light-primary-container text-light-on-primary font-label text-xs font-bold transition-colors cursor-pointer shadow-sm"
              >
                <UserCheck class="w-4 h-4" />
                <span>Setujui &amp; Plot Booth</span>
              </button>
            </template>

            <!-- APPROVED & PAID Actions -->
            <template v-else-if="app.status === 'APPROVED' || app.status === 'PAID'">
              <button
                v-if="app.tenants?.access_token"
                type="button"
                @click="copyAppPortalLink(app.id, app.tenants.access_token, app.brand_name)"
                class="inline-flex items-center gap-1.5 px-3 py-2 rounded-md bg-light-surface-container-lowest border border-light-outline-variant text-light-on-surface hover:bg-light-surface-container-low font-label text-xs font-semibold transition-colors cursor-pointer"
              >
                <Check v-if="copiedPortalAppId === app.id" class="w-3.5 h-3.5 text-light-primary" />
                <Copy v-else class="w-3.5 h-3.5 text-light-primary" />
                <span>{{ copiedPortalAppId === app.id ? 'Tersalin!' : 'Salin Link Portal' }}</span>
              </button>

              <a
                v-if="getApprovalWhatsappUrl({
                  brandName: app.brand_name,
                  picName: app.pic_name,
                  whatsapp: app.whatsapp,
                  boothNumber: app.assigned_booth_number || app.tenants?.booth_number,
                  portalToken: app.tenants?.access_token,
                })"
                :href="getApprovalWhatsappUrl({
                  brandName: app.brand_name,
                  picName: app.pic_name,
                  whatsapp: app.whatsapp,
                  boothNumber: app.assigned_booth_number || app.tenants?.booth_number,
                  portalToken: app.tenants?.access_token,
                })"
                target="_blank"
                rel="noopener noreferrer"
                class="inline-flex items-center gap-1.5 px-3.5 py-2 rounded-md bg-light-secondary-container text-light-primary hover:bg-light-primary hover:text-light-on-primary font-label text-xs font-bold transition-colors cursor-pointer"
              >
                <MessageSquare class="w-3.5 h-3.5" />
                <span>Kirim WA</span>
              </a>

              <button
                v-if="app.status === 'APPROVED'"
                type="button"
                @click="markApplicationPaid(app)"
                :disabled="updatingStatusId === app.id"
                class="inline-flex items-center gap-1.5 px-3.5 py-2 rounded-md bg-light-primary hover:bg-light-primary-container disabled:opacity-50 text-light-on-primary font-label text-xs font-bold transition-colors cursor-pointer shadow-sm"
              >
                <Loader2 v-if="updatingStatusId === app.id" class="w-3.5 h-3.5 animate-spin" />
                <BadgeCheck v-else class="w-4 h-4" />
                <span>Tandai Lunas (PAID)</span>
              </button>
            </template>
          </div>
        </article>
      </div>
    </template>

    <!-- ── Modal: Approve & Plot Booth ─────────────────────────────────── -->
    <Transition name="modal">
      <div v-if="approveModal.open" class="fixed inset-0 z-50 flex items-center justify-center p-4">
        <div class="absolute inset-0 bg-black/60 backdrop-blur-sm" @click="closeApproveModal" />
        <div class="relative bg-light-surface-container-lowest border border-light-outline-variant rounded-lg w-full max-w-md shadow-2xl z-10 overflow-hidden">
          <div class="flex items-center justify-between px-6 py-4 border-b border-light-outline-variant bg-light-surface-container-low">
            <div>
              <p class="font-label text-label-sm text-light-primary font-bold uppercase tracking-wider">Setujui &amp; Plot Booth</p>
              <h3 class="font-headline text-headline-md text-light-on-surface font-bold mt-0.5">{{ approveModal.app?.brand_name }}</h3>
            </div>
            <button @click="closeApproveModal" class="text-light-on-surface-variant hover:text-light-on-surface p-1 rounded-sm cursor-pointer">
              <X class="w-5 h-5" />
            </button>
          </div>

          <div class="p-6 pb-24 sm:pb-6 space-y-4 max-h-[85vh] overflow-y-auto">
            <div class="space-y-1.5">
              <label class="text-xs font-label font-semibold text-light-on-surface-variant block">
                Nomor / Kode Booth <span class="text-light-error">*</span>
              </label>
              <input
                v-model="approveModal.boothNumber"
                type="text"
                placeholder="Contoh: A-01 / B-12"
                class="w-full bg-light-surface-container-low border border-light-outline-variant focus:border-light-primary text-light-on-surface rounded-md px-3.5 py-2.5 text-sm font-mono font-bold focus:outline-none focus:ring-2 focus:ring-light-primary/20"
              />
            </div>

            <!-- 3-Way Revenue Split -->
            <div class="space-y-2 bg-light-surface-container-low border border-light-outline-variant rounded-md p-3.5">
              <div class="flex items-center justify-between flex-wrap gap-2">
                <span class="text-xs font-label font-semibold text-light-on-surface">Skema Bagi Hasil</span>
                <span class="font-mono text-xs px-2 py-0.5 rounded-full bg-light-surface-container-lowest border border-light-outline-variant tabular-nums font-semibold">
                  Potongan: <strong class="text-light-error">{{ approveTotalCut }}%</strong> • Tenant: <strong class="text-light-primary">{{ approveTenantTakeHome }}%</strong>
                </span>
              </div>
              <div class="grid grid-cols-2 gap-3 pt-1">
                <div class="space-y-1">
                  <label class="text-[11px] font-label font-semibold text-light-on-surface-variant block">Venue %</label>
                  <input
                    v-model.number="approveModal.venueCutPct"
                    type="number"
                    min="0"
                    max="100"
                    step="0.5"
                    class="w-full bg-light-surface-container-lowest border border-light-outline-variant text-light-on-surface rounded-md px-3 py-2 text-sm font-mono tabular-nums focus:outline-none focus:ring-2 focus:ring-light-primary"
                  />
                </div>
                <div class="space-y-1">
                  <label class="text-[11px] font-label font-semibold text-light-on-surface-variant block">Organizer %</label>
                  <input
                    v-model.number="approveModal.eoCutPct"
                    type="number"
                    min="0"
                    max="100"
                    step="0.5"
                    class="w-full bg-light-surface-container-lowest border border-light-outline-variant text-light-on-surface rounded-md px-3 py-2 text-sm font-mono tabular-nums focus:outline-none focus:ring-2 focus:ring-light-primary"
                  />
                </div>
              </div>
            </div>

            <div class="space-y-1.5">
              <label class="text-xs font-label font-semibold text-light-on-surface-variant block">
                Catatan Admin (Opsional)
              </label>
              <textarea
                v-model="approveModal.adminNotes"
                rows="2"
                placeholder="Catatan internal kurasi / penempatan listrik..."
                class="w-full bg-light-surface-container-low border border-light-outline-variant text-light-on-surface rounded-md px-3 py-2 text-xs font-body focus:outline-none focus:ring-2 focus:ring-light-primary resize-none"
              />
            </div>

            <div
              v-if="approveModal.error"
              class="flex items-start gap-2 text-xs text-light-error bg-light-error-container/20 border border-light-error/30 rounded-md px-3 py-2"
            >
              <AlertCircle class="w-4 h-4 shrink-0 mt-0.5" />
              <span>{{ approveModal.error }}</span>
            </div>

            <div class="flex justify-end gap-2.5 pt-2">
              <button
                type="button"
                @click="closeApproveModal"
                class="px-4 py-2 rounded-md font-label text-label-md font-semibold text-light-on-surface-variant hover:bg-light-surface-container transition-colors cursor-pointer"
              >
                Batal
              </button>
              <button
                type="button"
                @click="confirmApprove"
                :disabled="approveModal.submitting"
                class="inline-flex items-center gap-2 px-5 py-2 rounded-md bg-light-primary hover:bg-light-primary-container disabled:opacity-50 text-light-on-primary font-label text-label-md font-bold transition-colors cursor-pointer"
              >
                <Loader2 v-if="approveModal.submitting" class="w-4 h-4 animate-spin" />
                <Check v-else class="w-4 h-4" />
                <span>{{ approveModal.submitting ? 'Memproses…' : 'Setujui & Buat Portal' }}</span>
              </button>
            </div>
          </div>
        </div>
      </div>
    </Transition>

    <!-- ── Modal: Post-Approval Quick Share (Portal Link & WA) ─────────── -->
    <Transition name="modal">
      <div v-if="approvedSuccessModal.open" class="fixed inset-0 z-50 flex items-center justify-center p-4">
        <div class="absolute inset-0 bg-black/60 backdrop-blur-sm" @click="approvedSuccessModal.open = false" />
        <div class="relative bg-light-surface-container-lowest border border-light-outline-variant rounded-xl w-full max-w-md shadow-2xl z-10 p-6 space-y-5 text-center">
          <div class="w-14 h-14 rounded-full bg-light-secondary-container text-light-primary flex items-center justify-center mx-auto">
            <CheckCircle2 class="w-8 h-8" />
          </div>

          <div class="space-y-1">
            <h3 class="font-display font-bold text-lg text-light-on-surface">
              {{ approvedSuccessModal.brandName }} Lolos Kurasi!
            </h3>
            <p class="text-xs font-body text-light-on-surface-variant">
              Berhasil ditambahkan ke Database Brand &amp; lineup event di <strong class="font-mono text-light-primary">Booth {{ approvedSuccessModal.boothNumber }}</strong>.
            </p>
          </div>

          <div class="p-3 rounded-md bg-light-surface-container-low border border-light-outline-variant text-left">
            <span class="text-[11px] font-label font-semibold text-light-on-surface-variant block mb-1">Link Portal Tenant</span>
            <p class="font-mono text-xs text-light-primary break-all">
              {{ getPortalUrlFromToken(approvedSuccessModal.portalToken) }}
            </p>
          </div>

          <div class="grid grid-cols-1 sm:grid-cols-2 gap-2.5">
            <button
              type="button"
              @click="copySuccessModalPortalLink"
              class="inline-flex items-center justify-center gap-1.5 px-4 py-2.5 rounded-md bg-light-surface-container-low border border-light-outline-variant text-light-on-surface hover:bg-light-surface-container font-label text-xs font-bold transition-colors cursor-pointer"
            >
              <Check v-if="approvedSuccessModal.copied" class="w-4 h-4 text-light-primary" />
              <Copy v-else class="w-4 h-4 text-light-primary" />
              <span>{{ approvedSuccessModal.copied ? 'Link Tersalin!' : 'Salin Link Portal' }}</span>
            </button>

            <a
              v-if="getApprovalWhatsappUrl(approvedSuccessModal)"
              :href="getApprovalWhatsappUrl(approvedSuccessModal)"
              target="_blank"
              rel="noopener noreferrer"
              class="inline-flex items-center justify-center gap-1.5 px-4 py-2.5 rounded-md bg-light-primary hover:bg-light-primary-container text-light-on-primary font-label text-xs font-bold transition-colors cursor-pointer"
            >
              <MessageSquare class="w-4 h-4" />
              <span>Kirim WA</span>
            </a>
          </div>

          <button
            type="button"
            @click="approvedSuccessModal.open = false"
            class="w-full py-2 text-xs font-label font-semibold text-light-on-surface-variant hover:text-light-on-surface cursor-pointer"
          >
            Tutup
          </button>
        </div>
      </div>
    </Transition>

    <!-- ── Modal: Reject Application ───────────────────────────────────── -->
    <Transition name="modal">
      <div v-if="rejectModal.open" class="fixed inset-0 z-50 flex items-center justify-center p-4">
        <div class="absolute inset-0 bg-black/60 backdrop-blur-sm" @click="closeRejectModal" />
        <div class="relative bg-light-surface-container-lowest border border-light-outline-variant rounded-lg w-full max-w-md shadow-2xl z-10 overflow-hidden">
          <div class="flex items-center justify-between px-6 py-4 border-b border-light-outline-variant bg-light-surface-container-low">
            <div>
              <p class="font-label text-label-sm text-light-tertiary font-bold uppercase tracking-wider">Tolak Pendaftaran</p>
              <h3 class="font-headline text-headline-md text-light-on-surface font-bold mt-0.5">{{ rejectModal.app?.brand_name }}</h3>
            </div>
            <button @click="closeRejectModal" class="text-light-on-surface-variant hover:text-light-on-surface p-1 rounded-sm cursor-pointer">
              <X class="w-5 h-5" />
            </button>
          </div>

          <div class="p-6 space-y-4">
            <p class="text-xs font-body text-light-on-surface-variant">
              Status pendaftar akan diubah menjadi <strong class="text-light-tertiary">REJECTED</strong> dan tidak akan dimasukkan ke Database Brand maupun lineup event.
            </p>

            <div class="space-y-1.5">
              <label class="text-xs font-label font-semibold text-light-on-surface-variant block">
                Catatan / Alasan Penolakan (Opsional)
              </label>
              <textarea
                v-model="rejectModal.adminNotes"
                rows="3"
                placeholder="Contoh: Kuota kategori Food & Beverage sudah penuh."
                class="w-full bg-light-surface-container-low border border-light-outline-variant text-light-on-surface rounded-md px-3 py-2 text-xs font-body focus:outline-none focus:ring-2 focus:ring-light-tertiary resize-none"
              />
            </div>

            <div v-if="rejectModal.error" class="text-xs text-light-error bg-light-error-container/20 border border-light-error/30 rounded-md px-3 py-2">
              {{ rejectModal.error }}
            </div>

            <div class="flex justify-end gap-2.5 pt-2">
              <button
                type="button"
                @click="closeRejectModal"
                class="px-4 py-2 rounded-md font-label text-label-md font-semibold text-light-on-surface-variant hover:bg-light-surface-container transition-colors cursor-pointer"
              >
                Batal
              </button>
              <button
                type="button"
                @click="confirmReject"
                :disabled="rejectModal.submitting"
                class="inline-flex items-center gap-2 px-5 py-2 rounded-md bg-light-tertiary hover:opacity-90 disabled:opacity-50 text-light-on-tertiary font-label text-label-md font-bold transition-colors cursor-pointer"
              >
                <Loader2 v-if="rejectModal.submitting" class="w-4 h-4 animate-spin" />
                <XCircle v-else class="w-4 h-4" />
                <span>{{ rejectModal.submitting ? 'Memproses…' : 'Konfirmasi Tolak' }}</span>
              </button>
            </div>
          </div>
        </div>
      </div>
    </Transition>
  </div>
</template>

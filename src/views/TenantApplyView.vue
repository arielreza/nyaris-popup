<script setup>
import { ref, computed, onMounted, watch } from 'vue'
import { useRoute, useRouter } from 'vue-router'
import {
  Store,
  CalendarDays,
  MapPin,
  Loader2,
  AlertCircle,
  CheckCircle2,
  Send,
  RefreshCw,
  Info,
  Sparkles,
  ExternalLink,
  Banknote,
  Percent,
  FileText,
  ChevronDown,
  ChevronUp,
} from 'lucide-vue-next'
import { supabase } from '@/lib/supabase.js'
import { formatRupiah } from '@/lib/currency.js'

const route = useRoute()
const router = useRouter()

const PRESET_CATEGORIES = [
  'Fashion & Apparel',
  'Food & Beverage',
  'Beauty & Nail Art',
  'Accessories & Jewelry',
  'Interactive / Tarot / Photo',
  'Art & Collectibles',
  'Thrift & Vintage',
  'Other (Custom)',
]

// ─── State ────────────────────────────────────────────────────────────────────
const loadingEvents = ref(true)
const loadError = ref('')
const openEvents = ref([])

const selectedEventId = ref('')
const lockedEventMissing = ref(false)

const form = ref({
  brand_name: '',
  category: 'Food & Beverage',
  customCategory: '',
  instagram: '',
  pic_name: '',
  whatsapp: '',
  bank_info: '',
  portfolio_url: '',
  special_needs: '',
})

const submitting = ref(false)
const submitError = ref('')
const submittedResult = ref(null)
const agreedTnc = ref(false)
const tncOpen = ref(true)

const DEFAULT_TNC_POINTS = [
  'Pembayaran biaya registrasi / commitment fee (jika ada) hanya dilakukan setelah brand dinyatakan lolos kurasi oleh panitia.',
  'Penempatan nomor & posisi booth diatur sepenuhnya oleh tim penyelenggara sesuai layout venue.',
  'Seluruh transaksi penjualan di lokasi wajib dicatat melalui kasir terpusat PopUpPOS.',
  'Settlement / pencairan hasil penjualan bersih tenant dilakukan maksimal H+1 hingga H+2 setelah acara selesai.',
]

// ─── Computed ─────────────────────────────────────────────────────────────────
const routeEventId = computed(() => {
  const raw = route.params.eventId
  return typeof raw === 'string' ? raw.trim() : ''
})

const isEventLocked = computed(() => {
  return Boolean(routeEventId.value && !lockedEventMissing.value && selectedEvent.value)
})

const selectedEvent = computed(() => {
  return openEvents.value.find((ev) => ev.id === selectedEventId.value) || null
})

const selectedEventFee = computed(() => {
  return Math.max(0, Number(selectedEvent.value?.registration_fee ?? 0))
})

const selectedEventVenueCut = computed(() => {
  return Math.max(0, Number(selectedEvent.value?.default_venue_cut_pct ?? 10))
})

const selectedEventEoCut = computed(() => {
  return Math.max(0, Number(selectedEvent.value?.default_eo_cut_pct ?? 0))
})

const selectedEventTotalCut = computed(() => {
  return selectedEventVenueCut.value + selectedEventEoCut.value
})

const selectedEventTenantNetPct = computed(() => {
  return Math.max(0, 100 - selectedEventTotalCut.value)
})

watch(selectedEventId, () => {
  agreedTnc.value = false
})

// ─── Load Open Events via Public RPC ──────────────────────────────────────────
async function fetchOpenEvents() {
  loadingEvents.value = true
  loadError.value = ''
  lockedEventMissing.value = false

  try {
    const { data, error } = await supabase.rpc('get_open_events_for_application')
    if (error) throw error

    openEvents.value = Array.isArray(data) ? data : []

    if (routeEventId.value) {
      const matched = openEvents.value.find((ev) => ev.id === routeEventId.value)
      if (matched) {
        selectedEventId.value = matched.id
      } else {
        lockedEventMissing.value = true
        selectedEventId.value = ''
      }
    } else if (openEvents.value.length === 1) {
      selectedEventId.value = openEvents.value[0].id
    } else if (openEvents.value.length > 0 && !openEvents.value.some((e) => e.id === selectedEventId.value)) {
      selectedEventId.value = openEvents.value[0].id
    }
  } catch (err) {
    loadError.value = err?.message || 'Gagal memuat daftar event. Periksa koneksi internet Anda.'
  } finally {
    loadingEvents.value = false
  }
}

watch(routeEventId, () => {
  if (!loadingEvents.value) {
    if (routeEventId.value) {
      const matched = openEvents.value.find((ev) => ev.id === routeEventId.value)
      if (matched) {
        lockedEventMissing.value = false
        selectedEventId.value = matched.id
      } else {
        lockedEventMissing.value = true
        selectedEventId.value = ''
      }
    } else {
      lockedEventMissing.value = false
      if (openEvents.value.length > 0 && !selectedEventId.value) {
        selectedEventId.value = openEvents.value[0].id
      }
    }
  }
})

function switchToAllEvents() {
  lockedEventMissing.value = false
  if (openEvents.value.length > 0) {
    selectedEventId.value = openEvents.value[0].id
  }
  router.replace('/apply')
}

// ─── Submit Application ───────────────────────────────────────────────────────
async function handleSubmit() {
  submitError.value = ''

  if (!selectedEventId.value) {
    submitError.value = 'Silakan pilih event yang ingin diikuti terlebih dahulu.'
    return
  }

  const brandName = form.value.brand_name.trim()
  const finalCategory = form.value.category === 'Other (Custom)'
    ? form.value.customCategory.trim()
    : form.value.category
  const picName = form.value.pic_name.trim()
  const whatsapp = form.value.whatsapp.trim()

  if (!brandName) {
    submitError.value = 'Nama brand wajib diisi.'
    return
  }
  if (!finalCategory) {
    submitError.value = 'Kategori usaha wajib dipilih atau diisi.'
    return
  }
  if (!picName) {
    submitError.value = 'Nama PIC / Penanggung Jawab wajib diisi.'
    return
  }
  const waDigits = whatsapp.replace(/\D/g, '')
  if (!whatsapp || waDigits.length < 9) {
    submitError.value = 'Nomor WhatsApp PIC wajib diisi dengan nomor yang valid.'
    return
  }
  if (!agreedTnc.value) {
    submitError.value = 'Anda wajib menyetujui skema biaya registrasi, bagi hasil, serta syarat & ketentuan event.'
    return
  }

  submitting.value = true
  try {
    const { data, error } = await supabase.rpc('submit_tenant_application', {
      p_event_id: selectedEventId.value,
      p_brand_name: brandName,
      p_category: finalCategory,
      p_instagram: form.value.instagram.trim() || null,
      p_pic_name: picName,
      p_whatsapp: whatsapp,
      p_bank_info: form.value.bank_info.trim() || null,
      p_portfolio_url: form.value.portfolio_url.trim() || null,
      p_special_needs: form.value.special_needs.trim() || null,
    })

    if (error) throw error

    submittedResult.value = {
      id: data?.id || '',
      status: data?.status || 'PENDING',
      eventName: data?.event_name || selectedEvent.value?.name || 'Event Pop-Up',
      brandName,
      picName,
      whatsapp,
    }

    window.scrollTo({ top: 0, behavior: 'smooth' })
  } catch (err) {
    submitError.value = err?.message || 'Gagal mengirim pendaftaran. Silakan coba lagi.'
  } finally {
    submitting.value = false
  }
}

function resetForAnotherBrand() {
  submittedResult.value = null
  submitError.value = ''
  agreedTnc.value = false
  form.value = {
    brand_name: '',
    category: 'Food & Beverage',
    customCategory: '',
    instagram: '',
    pic_name: '',
    whatsapp: '',
    bank_info: '',
    portfolio_url: '',
    special_needs: '',
  }
}

onMounted(() => {
  fetchOpenEvents()
})
</script>

<template>
  <!-- ── Loading ──────────────────────────────────────────────────────────── -->
  <div
    v-if="loadingEvents"
    class="min-h-screen bg-light-surface flex flex-col items-center justify-center gap-4 text-light-on-surface px-4"
  >
    <Loader2 class="w-10 h-10 text-light-primary animate-spin" />
    <p class="text-light-on-surface-variant text-sm font-body tracking-wide">
      Memuat formulir pendaftaran tenant…
    </p>
  </div>

  <!-- ── Error Loading Events ─────────────────────────────────────────────── -->
  <div
    v-else-if="loadError"
    class="min-h-screen bg-light-surface flex items-center justify-center p-6 text-light-on-surface"
  >
    <div class="bg-light-surface-container-lowest border border-light-outline-variant rounded-2xl p-8 max-w-sm w-full flex flex-col items-center gap-4 text-center shadow-sm">
      <AlertCircle class="w-12 h-12 text-light-error" />
      <p class="text-light-on-surface font-display font-bold text-lg">Gagal Memuat Halaman</p>
      <p class="text-light-on-surface-variant text-sm font-body">{{ loadError }}</p>
      <button
        type="button"
        @click="fetchOpenEvents"
        class="inline-flex items-center gap-2 px-5 py-2.5 rounded-md bg-light-primary hover:bg-light-primary-container text-light-on-primary font-label text-sm font-bold transition-colors cursor-pointer"
      >
        <RefreshCw class="w-4 h-4" />
        <span>Coba Lagi</span>
      </button>
    </div>
  </div>

  <!-- ── Main Application Page ────────────────────────────────────────────── -->
  <div v-else class="min-h-screen bg-light-surface text-light-on-surface font-body selection:bg-light-primary/20">
    <div class="max-w-2xl mx-auto px-4 py-8 sm:py-10 space-y-6">

      <!-- ── Top Brand Hero Header ───────────────────────────────────────── -->
      <header class="bg-light-surface-container-lowest border border-light-outline-variant rounded-2xl p-6 space-y-3 shadow-sm">
        <div class="flex items-center justify-between gap-2 flex-wrap">
          <span class="inline-flex items-center gap-1.5 text-xs font-label font-bold tracking-widest text-light-primary uppercase">
            <Sparkles class="w-3.5 h-3.5" />
            PopUpPOS · Pendaftaran Tenant
          </span>
          <span class="inline-flex items-center gap-1.5 px-2.5 py-1 rounded-full text-xs font-label font-semibold bg-light-secondary-container text-light-primary">
            <span class="w-2 h-2 rounded-full bg-light-primary" />
            Open Tenant Call
          </span>
        </div>

        <h1 class="text-2xl sm:text-3xl font-display font-bold text-light-on-surface leading-tight">
          {{ isEventLocked ? selectedEvent.name : 'Daftar Sebagai Tenant Pop-Up' }}
        </h1>

        <p class="text-sm font-body text-light-on-surface-variant leading-relaxed">
          Isi data brand Anda untuk mengikuti proses kurasi tenant. Penentuan nomor booth dan konfirmasi keikutsertaan akan diinformasikan tim penyelenggara via WhatsApp.
        </p>

        <!-- Locked Event Metadata Strip -->
        <div
          v-if="isEventLocked"
          class="flex flex-wrap items-center gap-x-4 gap-y-1.5 pt-2 border-t border-light-outline-variant text-xs"
        >
          <span v-if="selectedEvent.event_dates" class="inline-flex items-center gap-1.5 text-light-primary font-label font-semibold">
            <CalendarDays class="w-4 h-4 shrink-0" />
            <span>{{ selectedEvent.event_dates }}</span>
          </span>
          <span v-if="selectedEvent.venue" class="inline-flex items-center gap-1.5 text-light-on-surface-variant font-body">
            <MapPin class="w-4 h-4 shrink-0 text-light-primary" />
            <span>{{ selectedEvent.venue }}</span>
          </span>
        </div>
      </header>

      <!-- ── Success Screen ──────────────────────────────────────────────── -->
      <section
        v-if="submittedResult"
        class="bg-light-surface-container-lowest border border-light-primary/40 rounded-2xl p-6 sm:p-8 shadow-sm space-y-5 text-center"
      >
        <div class="w-16 h-16 rounded-full bg-light-secondary-container text-light-primary flex items-center justify-center mx-auto">
          <CheckCircle2 class="w-9 h-9" />
        </div>

        <div class="space-y-2">
          <span class="inline-flex items-center gap-1.5 px-3 py-1 rounded-full bg-amber-100 text-warning-dark font-label text-xs font-bold uppercase tracking-wider">
            Status: {{ submittedResult.status }} (Menunggu Kurasi)
          </span>
          <h2 class="text-xl sm:text-2xl font-display font-bold text-light-on-surface">
            Pendaftaran Berhasil Dikirim!
          </h2>
          <p class="text-sm font-body text-light-on-surface-variant max-w-md mx-auto leading-relaxed">
            Terima kasih, <strong class="text-light-on-surface">{{ submittedResult.brandName }}</strong>. Data pendaftaran Anda untuk
            <strong class="text-light-primary">{{ submittedResult.eventName }}</strong> telah kami terima.
          </p>
        </div>

        <div class="bg-light-surface-container-low border border-light-outline-variant rounded-xl p-4 text-left space-y-2 text-xs text-light-on-surface-variant font-body">
          <p class="font-label font-bold text-light-on-surface text-xs uppercase tracking-wider">Tahap Selanjutnya</p>
          <ul class="list-disc pl-4 space-y-1.5 leading-relaxed">
            <li><strong class="text-light-on-surface">Tidak ada pembayaran di awal.</strong> Mohon tunggu konfirmasi hasil kurasi dari tim penyelenggara.</li>
            <li>Jika lolos kurasi, panitia akan menghubungi PIC (<strong class="text-light-on-surface">{{ submittedResult.picName }}</strong>) melalui WhatsApp <strong class="font-mono text-light-on-surface">{{ submittedResult.whatsapp }}</strong> beserta informasi nomor booth &amp; link Portal Tenant.</li>
          </ul>
        </div>

        <div class="pt-2">
          <button
            type="button"
            @click="resetForAnotherBrand"
            class="inline-flex items-center justify-center gap-2 px-5 py-2.5 rounded-md bg-light-surface-container-low hover:bg-light-surface-container border border-light-outline-variant text-light-on-surface font-label text-sm font-semibold transition-colors cursor-pointer"
          >
            Daftarkan Brand Lain
          </button>
        </div>
      </section>

      <!-- ── Locked Event Not Found / Closed ─────────────────────────────── -->
      <section
        v-else-if="lockedEventMissing"
        class="bg-light-surface-container-lowest border border-light-outline-variant rounded-2xl p-8 text-center space-y-4 shadow-sm"
      >
        <div class="w-14 h-14 rounded-full bg-light-tertiary-container text-light-tertiary flex items-center justify-center mx-auto">
          <AlertCircle class="w-7 h-7" />
        </div>
        <div class="space-y-1.5">
          <h2 class="font-display font-bold text-lg text-light-on-surface">
            Pendaftaran Event Ditutup atau Tidak Ditemukan
          </h2>
          <p class="text-sm font-body text-light-on-surface-variant max-w-md mx-auto">
            Event pada tautan ini sudah selesai atau tidak tersedia lagi untuk pendaftaran tenant baru.
          </p>
        </div>
        <button
          v-if="openEvents.length > 0"
          type="button"
          @click="switchToAllEvents"
          class="inline-flex items-center gap-2 px-5 py-2.5 rounded-md bg-light-primary hover:bg-light-primary-container text-light-on-primary font-label text-sm font-bold transition-colors cursor-pointer"
        >
          <span>Lihat {{ openEvents.length }} Event Aktif Lainnya</span>
          <ExternalLink class="w-4 h-4" />
        </button>
      </section>

      <!-- ── Empty State: No Active Events ───────────────────────────────── -->
      <section
        v-else-if="openEvents.length === 0"
        class="bg-light-surface-container-lowest border border-light-outline-variant rounded-2xl p-10 text-center space-y-4 shadow-sm"
      >
        <div class="w-16 h-16 rounded-full bg-light-surface-container-low border border-light-outline-variant flex items-center justify-center mx-auto">
          <Store class="w-8 h-8 text-light-on-surface-variant" />
        </div>
        <div class="space-y-1.5">
          <h2 class="font-display font-bold text-lg text-light-on-surface">Pendaftaran Belum Dibuka</h2>
          <p class="text-sm font-body text-light-on-surface-variant max-w-sm mx-auto">
            Saat ini belum ada jadwal event aktif yang membuka pendaftaran tenant. Pantau terus informasi terbaru dari penyelenggara!
          </p>
        </div>
      </section>

      <!-- ── Application Form ────────────────────────────────────────────── -->
      <form
        v-else
        @submit.prevent="handleSubmit"
        class="bg-light-surface-container-lowest border border-light-outline-variant rounded-2xl p-6 sm:p-8 shadow-sm space-y-6"
      >
        <!-- Event Picker (shown when visiting /apply without locked :eventId) -->
        <div v-if="!isEventLocked" class="space-y-2.5">
          <label class="text-xs font-label font-bold text-light-on-surface uppercase tracking-wider block">
            Pilih Event yang Diikuti <span class="text-light-error">*</span>
          </label>
          <div class="grid grid-cols-1 gap-2.5">
            <label
              v-for="ev in openEvents"
              :key="ev.id"
              :class="[
                'flex items-start gap-3 p-3.5 rounded-xl border cursor-pointer transition-all',
                selectedEventId === ev.id
                  ? 'bg-light-secondary-container/40 border-light-primary ring-2 ring-light-primary/15'
                  : 'bg-light-surface-container-low border-light-outline-variant hover:border-light-primary/60'
              ]"
            >
              <input
                type="radio"
                name="selectedEvent"
                :value="ev.id"
                v-model="selectedEventId"
                class="mt-1 accent-light-primary cursor-pointer"
              />
              <div class="min-w-0 flex-1 space-y-1">
                <p class="font-display font-bold text-sm text-light-on-surface leading-snug">{{ ev.name }}</p>
                <div class="flex flex-wrap items-center gap-x-3 gap-y-1 text-xs text-light-on-surface-variant">
                  <span v-if="ev.event_dates" class="inline-flex items-center gap-1 text-light-primary font-medium">
                    <CalendarDays class="w-3.5 h-3.5 shrink-0" />
                    {{ ev.event_dates }}
                  </span>
                  <span v-if="ev.venue" class="inline-flex items-center gap-1">
                    <MapPin class="w-3.5 h-3.5 shrink-0" />
                    {{ ev.venue }}
                  </span>
                </div>
              </div>
            </label>
          </div>
        </div>

        <!-- Dynamic Registration Fee & Revenue-Share Summary Card -->
        <div
          v-if="selectedEvent"
          class="rounded-xl bg-light-surface-container-low border border-light-primary/30 p-4 sm:p-5 space-y-3.5"
        >
          <div class="flex items-center justify-between gap-2 flex-wrap">
            <span class="font-label text-xs font-bold uppercase tracking-wider text-light-primary">
              Ringkasan Biaya &amp; Skema Bagi Hasil
            </span>
            <span class="font-label text-[11px] font-semibold text-light-on-surface-variant">
              {{ selectedEvent.name }}
            </span>
          </div>

          <div class="grid grid-cols-1 sm:grid-cols-2 gap-3">
            <!-- Biaya Registrasi -->
            <div class="rounded-lg bg-light-surface-container-lowest border border-light-outline-variant p-3.5 flex flex-col justify-between gap-1.5">
              <div class="flex items-center gap-1.5 text-xs font-label font-semibold text-light-on-surface-variant">
                <Banknote class="w-4 h-4 text-light-primary shrink-0" />
                <span>Biaya Registrasi</span>
              </div>
              <div class="flex items-center gap-2 flex-wrap">
                <span
                  v-if="selectedEventFee === 0"
                  class="inline-flex items-center px-2.5 py-0.5 rounded-full bg-light-secondary-container text-light-primary font-label text-sm font-bold"
                >
                  Gratis
                </span>
                <span
                  v-else
                  class="font-mono text-lg font-bold text-light-on-surface tabular-nums"
                >
                  {{ formatRupiah(selectedEventFee) }}
                </span>
              </div>
              <p class="text-[11px] text-light-on-surface-variant font-body">
                {{ selectedEventFee === 0 ? 'Tanpa biaya komitmen / pendaftaran' : 'Dibayarkan setelah lolos kurasi' }}
              </p>
            </div>

            <!-- Skema Bagi Hasil -->
            <div class="rounded-lg bg-light-surface-container-lowest border border-light-outline-variant p-3.5 flex flex-col justify-between gap-1.5">
              <div class="flex items-center gap-1.5 text-xs font-label font-semibold text-light-on-surface-variant">
                <Percent class="w-4 h-4 text-light-primary shrink-0" />
                <span>Skema Bagi Hasil</span>
              </div>
              <div v-if="selectedEventTotalCut === 0">
                <p class="font-mono text-sm font-bold text-light-primary tabular-nums">
                  0% (Tenant Terima 100%)
                </p>
              </div>
              <div v-else class="space-y-0.5">
                <p class="font-mono text-xs text-light-on-surface-variant tabular-nums">
                  Venue {{ selectedEventVenueCut }}% + Organizer {{ selectedEventEoCut }}% = <strong class="text-light-on-surface">Total {{ selectedEventTotalCut }}%</strong>
                </p>
                <p class="font-mono text-sm font-bold text-light-primary tabular-nums">
                  Tenant Terima {{ selectedEventTenantNetPct }}%
                </p>
              </div>
              <p class="text-[11px] text-light-on-surface-variant font-body">
                Otomatis terhitung di sistem PopUpPOS
              </p>
            </div>
          </div>

          <div class="flex items-start gap-2 text-[11px] text-light-on-surface-variant font-body pt-0.5">
            <Info class="w-3.5 h-3.5 text-light-primary shrink-0 mt-0.5" />
            <p class="leading-relaxed">
              Skema bagi hasil dapat berbeda per kategori dan akan dikonfirmasi ulang saat lolos kurasi. Penempatan nomor booth diatur oleh panitia.
            </p>
          </div>
        </div>

        <!-- Section: Brand Info -->
        <div class="space-y-4">
          <div class="border-b border-light-outline-variant pb-1.5">
            <h2 class="font-label text-xs font-bold uppercase tracking-wider text-light-primary">
              1. Informasi Brand
            </h2>
          </div>

          <div class="grid grid-cols-1 sm:grid-cols-2 gap-4">
            <div class="space-y-1.5 sm:col-span-2">
              <label for="apply-brand" class="text-xs font-label font-semibold text-light-on-surface-variant block">
                Nama Brand <span class="text-light-error">*</span>
              </label>
              <input
                id="apply-brand"
                v-model="form.brand_name"
                type="text"
                required
                placeholder="Contoh: Kopi Senja / Studio Keramik"
                class="w-full bg-light-surface-container-low border border-light-outline-variant focus:border-light-primary text-light-on-surface placeholder:text-light-on-surface-variant/70 rounded-md px-3.5 py-2.5 text-sm font-body focus:outline-none focus:ring-2 focus:ring-light-primary/20 transition-colors"
              />
            </div>

            <div class="space-y-1.5">
              <label for="apply-category" class="text-xs font-label font-semibold text-light-on-surface-variant block">
                Kategori Usaha <span class="text-light-error">*</span>
              </label>
              <select
                id="apply-category"
                v-model="form.category"
                required
                class="w-full bg-light-surface-container-low border border-light-outline-variant focus:border-light-primary text-light-on-surface rounded-md px-3.5 py-2.5 text-sm font-body focus:outline-none focus:ring-2 focus:ring-light-primary/20 transition-colors cursor-pointer"
              >
                <option v-for="cat in PRESET_CATEGORIES" :key="cat" :value="cat">
                  {{ cat }}
                </option>
              </select>
            </div>

            <div class="space-y-1.5">
              <label for="apply-instagram" class="text-xs font-label font-semibold text-light-on-surface-variant block">
                Akun Instagram
              </label>
              <input
                id="apply-instagram"
                v-model="form.instagram"
                type="text"
                placeholder="Contoh: @kopisenja.id"
                class="w-full bg-light-surface-container-low border border-light-outline-variant focus:border-light-primary text-light-on-surface placeholder:text-light-on-surface-variant/70 rounded-md px-3.5 py-2.5 text-sm font-body focus:outline-none focus:ring-2 focus:ring-light-primary/20 transition-colors"
              />
            </div>

            <div v-if="form.category === 'Other (Custom)'" class="space-y-1.5 sm:col-span-2">
              <label for="apply-custom-cat" class="text-xs font-label font-semibold text-light-primary block">
                Tulis Kategori Lainnya <span class="text-light-error">*</span>
              </label>
              <input
                id="apply-custom-cat"
                v-model="form.customCategory"
                type="text"
                required
                placeholder="Contoh: Lilin Aromaterapi / Handmade Goods"
                class="w-full bg-light-surface-container-low border border-light-primary text-light-on-surface placeholder:text-light-on-surface-variant/70 rounded-md px-3.5 py-2.5 text-sm font-body focus:outline-none focus:ring-2 focus:ring-light-primary/20 transition-colors"
              />
            </div>
          </div>
        </div>

        <!-- Section: PIC & Contact -->
        <div class="space-y-4">
          <div class="border-b border-light-outline-variant pb-1.5">
            <h2 class="font-label text-xs font-bold uppercase tracking-wider text-light-primary">
              2. Kontak Penanggung Jawab (PIC)
            </h2>
          </div>

          <div class="grid grid-cols-1 sm:grid-cols-2 gap-4">
            <div class="space-y-1.5">
              <label for="apply-pic" class="text-xs font-label font-semibold text-light-on-surface-variant block">
                Nama PIC <span class="text-light-error">*</span>
              </label>
              <input
                id="apply-pic"
                v-model="form.pic_name"
                type="text"
                required
                placeholder="Contoh: Nadia Kusuma"
                class="w-full bg-light-surface-container-low border border-light-outline-variant focus:border-light-primary text-light-on-surface placeholder:text-light-on-surface-variant/70 rounded-md px-3.5 py-2.5 text-sm font-body focus:outline-none focus:ring-2 focus:ring-light-primary/20 transition-colors"
              />
            </div>

            <div class="space-y-1.5">
              <label for="apply-wa" class="text-xs font-label font-semibold text-light-on-surface-variant block">
                Nomor WhatsApp Aktif <span class="text-light-error">*</span>
              </label>
              <input
                id="apply-wa"
                v-model="form.whatsapp"
                type="tel"
                inputmode="tel"
                required
                placeholder="Contoh: 081234567890"
                class="w-full bg-light-surface-container-low border border-light-outline-variant focus:border-light-primary text-light-on-surface placeholder:text-light-on-surface-variant/70 rounded-md px-3.5 py-2.5 text-sm font-mono tabular-nums focus:outline-none focus:ring-2 focus:ring-light-primary/20 transition-colors"
              />
            </div>
          </div>
        </div>

        <!-- Section: Additional Info (Optional) -->
        <div class="space-y-4">
          <div class="border-b border-light-outline-variant pb-1.5">
            <h2 class="font-label text-xs font-bold uppercase tracking-wider text-light-primary">
              3. Informasi Tambahan (Opsional)
            </h2>
          </div>

          <div class="space-y-4">
            <div class="space-y-1.5">
              <label for="apply-bank" class="text-xs font-label font-semibold text-light-on-surface-variant block">
                Rekening Pencairan Penjualan (Bisa Menyusul)
              </label>
              <input
                id="apply-bank"
                v-model="form.bank_info"
                type="text"
                placeholder="Contoh: BCA 0118492031 a.n. Nadia Kusuma"
                class="w-full bg-light-surface-container-low border border-light-outline-variant focus:border-light-primary text-light-on-surface placeholder:text-light-on-surface-variant/70 rounded-md px-3.5 py-2.5 text-sm font-mono tabular-nums focus:outline-none focus:ring-2 focus:ring-light-primary/20 transition-colors"
              />
            </div>

            <div class="space-y-1.5">
              <label for="apply-portfolio" class="text-xs font-label font-semibold text-light-on-surface-variant block">
                Link Portofolio / Katalog Produk
              </label>
              <input
                id="apply-portfolio"
                v-model="form.portfolio_url"
                type="text"
                placeholder="Contoh: https://instagram.com/kopisenja atau link Google Drive"
                class="w-full bg-light-surface-container-low border border-light-outline-variant focus:border-light-primary text-light-on-surface placeholder:text-light-on-surface-variant/70 rounded-md px-3.5 py-2.5 text-sm font-body focus:outline-none focus:ring-2 focus:ring-light-primary/20 transition-colors"
              />
            </div>

            <div class="space-y-1.5">
              <label for="apply-needs" class="text-xs font-label font-semibold text-light-on-surface-variant block">
                Kebutuhan Khusus Booth
              </label>
              <textarea
                id="apply-needs"
                v-model="form.special_needs"
                rows="3"
                placeholder="Contoh: Butuh colokan listrik 500W untuk mesin kopi, bawa rak pakaian sendiri, dll."
                class="w-full bg-light-surface-container-low border border-light-outline-variant focus:border-light-primary text-light-on-surface placeholder:text-light-on-surface-variant/70 rounded-md px-3.5 py-2.5 text-sm font-body focus:outline-none focus:ring-2 focus:ring-light-primary/20 transition-colors resize-none"
              />
            </div>
          </div>
        </div>

        <!-- Section: Syarat & Ketentuan (TnC) Accordion -->
        <div
          v-if="selectedEvent"
          class="rounded-xl bg-light-surface-container-low border border-light-outline-variant overflow-hidden"
        >
          <button
            type="button"
            @click="tncOpen = !tncOpen"
            class="w-full px-4 py-3 flex items-center justify-between gap-2 text-left hover:bg-light-surface-container transition-colors cursor-pointer"
            :aria-expanded="tncOpen"
          >
            <span class="inline-flex items-center gap-2 font-label text-xs font-bold uppercase tracking-wider text-light-on-surface">
              <FileText class="w-4 h-4 text-light-primary shrink-0" />
              Syarat &amp; Ketentuan (TnC) Event
            </span>
            <ChevronUp v-if="tncOpen" class="w-4 h-4 text-light-on-surface-variant shrink-0" />
            <ChevronDown v-else class="w-4 h-4 text-light-on-surface-variant shrink-0" />
          </button>

          <div
            v-if="tncOpen"
            class="px-4 pb-4 pt-3 border-t border-light-outline-variant bg-light-surface-container-lowest text-xs text-light-on-surface-variant font-body leading-relaxed"
          >
            <ul class="list-disc pl-4 space-y-1.5 text-light-on-surface">
              <li v-for="(pt, idx) in DEFAULT_TNC_POINTS" :key="idx">
                {{ pt }}
              </li>
            </ul>

            <div
              v-if="selectedEvent.tnc_text?.trim()"
              class="mt-3 pt-3 border-t border-light-outline-variant space-y-1.5"
            >
              <p class="font-label text-[11px] font-bold uppercase tracking-wider text-light-on-surface-variant">
                Ketentuan Tambahan Event:
              </p>
              <div class="whitespace-pre-line text-light-on-surface">
                {{ selectedEvent.tnc_text.trim() }}
              </div>
            </div>
          </div>
        </div>

        <!-- Mandatory Agreement Checkbox -->
        <label class="flex items-start gap-3 p-3.5 rounded-xl bg-light-surface-container-low border border-light-outline-variant hover:border-light-primary/60 transition-colors cursor-pointer select-none">
          <input
            v-model="agreedTnc"
            type="checkbox"
            class="mt-0.5 w-4 h-4 rounded text-light-primary focus:ring-light-primary border-light-outline-variant accent-light-primary cursor-pointer shrink-0"
          />
          <span class="text-xs font-body text-light-on-surface leading-relaxed">
            Saya telah membaca dan menyetujui skema biaya registrasi, bagi hasil, serta syarat &amp; ketentuan event ini. <span class="text-light-error font-bold">*</span>
          </span>
        </label>

        <!-- Validation / Submit Error -->
        <div
          v-if="submitError"
          class="flex items-start gap-2.5 p-3.5 rounded-lg bg-light-error-container/30 border border-light-error/40 text-xs text-light-error font-body"
          role="alert"
        >
          <AlertCircle class="w-4 h-4 shrink-0 mt-0.5" />
          <span class="leading-relaxed">{{ submitError }}</span>
        </div>

        <!-- Submit Button -->
        <button
          type="submit"
          :disabled="submitting || !selectedEventId || !agreedTnc"
          class="w-full py-3.5 px-5 rounded-md bg-light-primary hover:bg-light-primary-container disabled:opacity-50 disabled:cursor-not-allowed text-light-on-primary font-label font-bold text-sm shadow-sm transition-all flex items-center justify-center gap-2 cursor-pointer active:scale-[0.99]"
        >
          <Loader2 v-if="submitting" class="w-4 h-4 animate-spin" />
          <Send v-else class="w-4 h-4" />
          <span>{{ submitting ? 'Mengirim Pendaftaran…' : 'Kirim Pendaftaran Tenant' }}</span>
        </button>
      </form>

      <!-- Footer -->
      <footer class="text-center text-light-on-surface-variant font-body text-xs pb-4">
        PopUpPOS · Formulir Pendaftaran Tenant Resmi
      </footer>
    </div>
  </div>
</template>

<script setup>
import { onMounted, computed } from 'vue'
import { useRoute } from 'vue-router'
import { useAuth } from '@/lib/useAuth.js'
import { useEvents } from '@/lib/useEvents.js'
import GlobalNavigation from '@/components/GlobalNavigation.vue'

const { initAuth, isAuthenticated } = useAuth()
const { fetchEvents } = useEvents()
const route = useRoute()

const showNav = computed(() => {
  // Show navigation only for authenticated POS & Admin views, hide on Login, Tenant Portal & Public Apply
  if (!isAuthenticated.value) return false
  if (
    route.name === 'Login' ||
    route.name === 'TenantPortal' ||
    route.name === 'TenantApply' ||
    route.name === 'TenantApplyEvent'
  ) {
    return false
  }
  if (route.path.startsWith('/tenant/') || route.path === '/apply' || route.path.startsWith('/apply/')) {
    return false
  }
  return true
})

onMounted(async () => {
  await initAuth()
  if (isAuthenticated.value) {
    fetchEvents().catch((err) => {
      console.warn('Failed to prefetch events in App.vue:', err.message)
    })
  }
})
</script>

<template>
  <div class="min-h-screen bg-light-surface text-light-on-surface font-body antialiased flex flex-col lg:flex-row overflow-x-hidden w-full max-w-full">
    <!-- Global Navigation: Desktop Left Sidebar (w-64 / 256px) & Mobile Bottom Nav (72px) -->
    <GlobalNavigation v-if="showNav" />

    <!-- Main Content Area with Desktop Sidebar & Mobile Bottom Nav Clearance -->
    <div class="flex-1 min-w-0 overflow-x-hidden w-full max-w-full" :class="{ 'pb-[76px] lg:pb-0 lg:pl-64': showNav }">
      <router-view />
    </div>
  </div>
</template>

<style>
/* Global styles are handled via src/style.css */
</style>

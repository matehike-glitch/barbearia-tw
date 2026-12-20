// Barbearia TW — service worker mínimo, SEM cache.
// Existe só para o Chrome liberar "Instalar app"; sempre busca na rede,
// então o app nunca fica preso numa versão velha.
self.addEventListener('install', function () { self.skipWaiting(); });
self.addEventListener('activate', function (e) { e.waitUntil(clients.claim()); });
self.addEventListener('fetch', function (e) { e.respondWith(fetch(e.request)); });

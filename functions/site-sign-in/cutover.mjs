// The registry after one site moved to BiziOps. Tests and drills use it; the live change
// is the same edit made in sites.json. Swap the two sources to go back.
export function cutover(registry, host, client) {
  const site = registry.sites[host];
  const from = site.defaultSource;
  return { ...registry, sites: { ...registry.sites, [host]: {
    ...site, defaultSource: 'biziops', closed: [from],
    clients: { ...site.clients, biziops: site.clients.biziops ?? client },
    ...(site.forward && { forward: site.forward.map((rule) => ({ ...rule, source: 'biziops' })) }),
  } } };
}

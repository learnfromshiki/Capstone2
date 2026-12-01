/** @type {import('next').NextConfig} */

// Sent with every page and API response.
const securityHeaders = [
  // Nobody may show the site inside a frame on another site, so the admin
  // panel and checkout cannot be overlaid by a look-alike page (clickjacking).
  { key: 'X-Frame-Options', value: 'DENY' },
  { key: 'Content-Security-Policy', value: "frame-ancestors 'none'" },
  // Browsers must trust the declared file type instead of guessing it.
  { key: 'X-Content-Type-Options', value: 'nosniff' },
  // Other sites see only our domain, never full page addresses.
  { key: 'Referrer-Policy', value: 'strict-origin-when-cross-origin' },
  // The camera is used for review and chat photos; nothing else is needed.
  { key: 'Permissions-Policy', value: 'camera=(self), microphone=(), geolocation=(), payment=()' },
];

const nextConfig = {
  // Do not advertise the framework in every response.
  poweredByHeader: false,
  images: {
    // Product, shop and profile photos live in Supabase Storage.
    remotePatterns: [
      {
        protocol: 'https',
        hostname: '*.supabase.co',
        pathname: '/storage/v1/**',
      },
    ],
  },
  async headers() {
    return [{ source: '/:path*', headers: securityHeaders }];
  },
  // Browsers ask for /favicon.ico on every site by themselves; answer with
  // the site icon instead of a 404 in every page's console.
  async rewrites() {
    return [{ source: '/favicon.ico', destination: '/icon.svg' }];
  },
};

module.exports = nextConfig;

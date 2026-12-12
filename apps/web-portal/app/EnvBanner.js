import { connection } from 'next/server';

const colors = { dev: '#2563eb', test: '#d97706', prod: '#dc2626' };

// Server-only, read per request: NEXT_PUBLIC_* is inlined at build, and without connection() the 404 page is prerendered with the build-time value.
export default async function EnvBanner() {
  await connection();
  const env = process.env.APP_ENV || 'local';
  return (
    <div style={{ background: colors[env] ?? '#4b5563', color: 'white', padding: '0.5rem 1.5rem' }}>
      Ortam: <strong>{env.toUpperCase()}</strong>
    </div>
  );
}

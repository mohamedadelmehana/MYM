# MYM Loyalty — presentation demo

This build is a frontend-only interactive prototype for presenting the MYM loyalty experience to a barber shop owner. It uses seeded local mock data, React state, `localStorage` persistence, Tailwind CSS, and Framer Motion. No real authentication, database, backend API, QR code, or external service is required.

Run it with:

```bash
npm install
npm run dev
```

Use the **DEMO MODE** switcher to move between the Customer Demo and Barber Admin. The complete demo flow works locally: customer submits a haircut request → admin confirms it → confirmed visits increase → rewards unlock. Use **Settings → Reset demo data** to restore the original scenario.

## Still to build
Landing page, Arabic/RTL, shop sign-up, staff invites, overview stats, customer search, manual visit entry, reward settings, QR generate/download/regenerate, shop settings and logo upload, super admin screens, Framer Motion, Lucide, component split.

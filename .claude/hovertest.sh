#!/bin/bash
# Tester hover-kortet (ECharts-tooltipen) og klikk på en prikk i kartet på PC, og at touch ikke får hover-kort.
# Kjør etter endringer i tooltipHtml, settHover, skjulTip, HOVER_FORSINKELSE eller klikkhåndteringen i initKart.
# Bruk: .claude/hovertest.sh [url] [ID] [mork] [bilde=fil.png]
#   url   standard http://127.0.0.1:8001/   ID  reisemålet det pekes på, standard JPN-HOK
#   mork  mørk modus                       bilde=…  lagrer et utsnitt av kortet (sti fra der skriptet kjøres)
# Lokalt: kjør «python3 lag_reisekart.py» og start serveren på 8001 først (preview_start eller python3 -m http.server).
# Krever Node og Playwright med Chromium (se skjermbilde.sh). Avslutter med kode 1 hvis en sjekk feiler.
set -euo pipefail

url="http://127.0.0.1:8001/"; id="JPN-HOK"; farge="light"; bilde=""
for a in "$@"; do
  case "$a" in
    http*) url="$a" ;;
    mork) farge="dark" ;;
    bilde=*) bilde="$(cd "$(dirname "${a#bilde=}")" && pwd)/$(basename "${a#bilde=}")" ;;
    *) id="$a" ;;
  esac
done
case "$url" in
  https://stam.pe/*|http://localhost:*|http://127.0.0.1:*) ;;
  *) echo "Bare https://stam.pe/... og http://localhost:<port>/... er tillatt" >&2; exit 1 ;;
esac

if ! command -v node >/dev/null || ! NODE_PATH="$(npm root -g)" node -e "require('playwright')" 2>/dev/null; then
  echo "Mangler Node eller Playwright — se installasjon øverst i .claude/skjermbilde.sh" >&2
  exit 1
fi

# Skyen: samme proxyoppsett som skjermbilde.sh (se forklaringen der).
proxy=""
spki=""
ca=/root/.ccr/ca-bundle.crt
if [ -n "${HTTPS_PROXY:-}" ] && [ -f "$ca" ]; then
  proxy="$HTTPS_PROXY"
  tmp=$(mktemp -d)
  trap 'rm -rf "$tmp"' EXIT
  csplit -s -z -f "$tmp/ca-" "$ca" '/-----BEGIN CERTIFICATE-----/' '{*}'
  spki=$(for f in "$tmp"/ca-*; do
    if openssl x509 -in "$f" -noout -subject 2>/dev/null | grep -q 'O = Anthropic'; then
      openssl x509 -in "$f" -pubkey -noout | openssl pkey -pubin -outform der \
        | openssl dgst -sha256 -binary | base64
    fi
  done | sort -u | paste -sd, -)
fi

URL="$url" ID="$id" FARGE="$farge" BILDE="$bilde" PROXY="$proxy" SPKI="$spki" NODE_PATH="$(npm root -g)" node - <<'JS'
const pw = require('playwright');
const e = process.env;
const args = e.PROXY
  ? ['--proxy-server=' + e.PROXY, '--proxy-bypass-list=localhost;127.0.0.1',
     '--ignore-certificate-errors-spki-list=' + e.SPKI,
     '--use-gl=swiftshader', '--enable-unsafe-swiftshader', '--ignore-gpu-blocklist']
  : [];
let feilet = 0;
const sjekk = (navn, ok, verdi) => {
  console.log(`${ok ? 'OK  ' : 'FEIL'} ${navn}: ${JSON.stringify(verdi)}`);
  if (!ok) feilet++;
};

async function aapne(ctx, navn) {
  const side = await ctx.newPage();
  side.on('pageerror', f => sjekk(navn + ': JS-feil', false, f.message));
  await side.goto(e.URL, { waitUntil: 'networkidle', timeout: 60000 });
  await side.waitForFunction(() => window.kart);
  return side;
}
// Teksten i hover-kortet hvis det synes, ellers null.
const kortet = side => side.evaluate(() => {
  const t = [...document.querySelectorAll('.tt')].find(el => {
    const s = getComputedStyle(el.parentElement);
    return el.offsetParent && s.opacity !== '0' && s.display !== 'none' && s.visibility !== 'hidden';
  });
  return t ? t.innerText.replace(/\s*\n\s*/g, ' | ').slice(0, 120) : null;
});

(async () => {
  const nettleser = await pw.chromium.launch({ args });

  // PC: mus
  const side = await aapne(await nettleser.newContext({ viewport: { width: 1300, height: 900 }, colorScheme: e.FARGE }), 'PC');
  const info = await side.evaluate(id => {
    const d = DATA.dest.find(x => x.id === id), v = kart.getOption().series[0].data.find(x => x.name === id);
    if (!d || !v) return null;
    const r = kart.getDom().getBoundingClientRect(), k = document.getElementById('kart').getBoundingClientRect();
    for (const dx of [0, 360, -360]) {   // kartet går rundt jorda: finn kopien som synes
      const q = kart.convertToPixel({ geoIndex: 0 }, [v.value[0] + dx, v.value[1]]);
      const x = q[0] + r.left, y = q[1] + r.top;
      if (x > k.left + 20 && x < k.right - 20 && y > k.top + 20 && y < k.bottom - 20) return { x, y, navn: navn(d), ms: HOVER_FORSINKELSE };
    }
    return { navn: navn(d) };
  }, e.ID);
  if (!info || info.x == null) {
    console.error(info ? `${e.ID} synes ikke i startvisningen` : `Fant ikke reisemålet ${e.ID}`);
    process.exit(1);
  }
  const { x, y, ms } = info;
  const ute = async () => { await side.mouse.move(x - 80, y + 80, { steps: 3 }); await side.waitForTimeout(150); };

  await ute(); await side.mouse.move(x, y, { steps: 5 });
  await side.waitForTimeout(ms / 2);
  sjekk(`ingen kort før ${ms} ms`, (await kortet(side)) === null, await kortet(side));
  await side.waitForTimeout(ms / 2 + 300);
  let tekst = await kortet(side);
  sjekk('kortet vises etter forsinkelsen', !!tekst && tekst.includes(info.navn), tekst);
  if (e.BILDE && tekst) {
    await side.screenshot({ path: e.BILDE, clip: { x: Math.max(0, x - 400), y: Math.max(0, y - 250), width: 800, height: 500 } });
    console.log('Bilde: ' + e.BILDE);
  }
  await ute();
  sjekk('kortet forsvinner når pekeren går ut', (await kortet(side)) === null, await kortet(side));

  await side.mouse.move(x, y, { steps: 3 });
  await side.waitForTimeout(ms + 300);
  await side.mouse.down();
  await side.waitForTimeout(50);   // kortet har ingen uttoning (transitionDuration og hideDelay: 0)
  sjekk('museknapp ned skjuler kortet', (await kortet(side)) === null, await kortet(side));
  await side.mouse.up();
  await side.waitForTimeout(300);
  const valgt = await side.evaluate(() => state.valgt);
  sjekk('klikk åpner detaljkortet', valgt === e.ID, valgt);
  await side.mouse.move(x + 1, y); await side.waitForTimeout(ms + 300);
  sjekk('kortet kommer ikke tilbake for valgt prikk', (await kortet(side)) === null, await kortet(side));

  await ute(); await side.mouse.move(x, y, { steps: 3 });
  await side.waitForTimeout(ms / 2);
  await side.mouse.down(); await side.mouse.up();
  await side.waitForTimeout(ms + 300);
  sjekk('rask klikk: ingen kort etterpå', (await kortet(side)) === null, await kortet(side));

  // Touch: ingen hover-kort
  const mobil = await aapne(await nettleser.newContext({ ...pw.devices['iPhone 13'], colorScheme: e.FARGE }), 'Touch');
  const vis = await mobil.evaluate(() => kart.getOption().tooltip[0].show);
  sjekk('touch har ikke hover-kort', vis === false, vis);

  await nettleser.close();
  console.log(feilet ? `${feilet} sjekk(er) feilet` : 'Alle sjekker OK');
  process.exit(feilet ? 1 : 0);
})().catch(f => { console.error(f.message); process.exit(1); });
JS

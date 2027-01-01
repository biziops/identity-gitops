/* Lucide icons — https://lucide.dev
ISC License

Copyright (c) 2026 Lucide Icons and Contributors

Permission to use, copy, modify, and/or distribute this software for any
purpose with or without fee is hereby granted, provided that the above
copyright notice and this permission notice appear in all copies.

THE SOFTWARE IS PROVIDED "AS IS" AND THE AUTHOR DISCLAIMS ALL WARRANTIES
WITH REGARD TO THIS SOFTWARE INCLUDING ALL IMPLIED WARRANTIES OF
MERCHANTABILITY AND FITNESS. IN NO EVENT SHALL THE AUTHOR BE LIABLE FOR
ANY SPECIAL, DIRECT, INDIRECT, OR CONSEQUENTIAL DAMAGES OR ANY DAMAGES
WHATSOEVER RESULTING FROM LOSS OF USE, DATA OR PROFITS, WHETHER IN AN
ACTION OF CONTRACT, NEGLIGENCE OR OTHER TORTIOUS ACTION, ARISING OUT OF
OR IN CONNECTION WITH THE USE OR PERFORMANCE OF THIS SOFTWARE.

---

The following Lucide icons are derived from the Feather project:

airplay, alert-circle, alert-octagon, alert-triangle, aperture, arrow-down-circle, arrow-down-left, arrow-down-right, arrow-down, arrow-left-circle, arrow-left, arrow-right-circle, arrow-right, arrow-up-circle, arrow-up-left, arrow-up-right, arrow-up, at-sign, calendar, cast, check, chevron-down, chevron-left, chevron-right, chevron-up, chevrons-down, chevrons-left, chevrons-right, chevrons-up, circle, clipboard, clock, code, columns, command, compass, corner-down-left, corner-down-right, corner-left-down, corner-left-up, corner-right-down, corner-right-up, corner-up-left, corner-up-right, crosshair, database, divide-circle, divide-square, dollar-sign, download, external-link, feather, frown, hash, headphones, help-circle, info, italic, key, layout, life-buoy, link-2, link, loader, lock, log-in, log-out, maximize, meh, minimize, minimize-2, minus-circle, minus-square, minus, monitor, moon, more-horizontal, more-vertical, move, music, navigation-2, navigation, octagon, pause-circle, percent, plus-circle, plus-square, plus, power, radio, rss, search, server, share, shopping-bag, sidebar, smartphone, smile, square, table-2, tablet, target, terminal, trash-2, trash, triangle, tv, type, upload, x-circle, x-octagon, x-square, x, zoom-in, zoom-out

The MIT License (MIT) (for the icons listed above)

Copyright (c) 2013-present Cole Bemis

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.

*/
(() => {
const currentScript = document.currentScript;
const scriptElement = currentScript || document.querySelector('script[src*="/re8ch-navigator.js"]');
// own:script
const scriptUrl = new URL(scriptElement?.src || 'https://brand-assets.re8ch.com/dist/re8ch-navigator.js', document.baseURI);
// own:end
const COMPONENT_BASE = scriptUrl.href.replace(/\/re8ch-navigator\.js(?:\?.*)?$/, '');
const componentReleaseMatch = scriptUrl.pathname.match(/^(.*)\/dist\/navigator\/[^/]+\/re8ch-navigator\.js$/);
const ASSET_BASE = componentReleaseMatch
  ? `${scriptUrl.origin}${componentReleaseMatch[1]}`
  : COMPONENT_BASE.replace(/\/dist(?:\/current)?$/, '');
const CSS_HREF = `${COMPONENT_BASE}/re8ch-navigator.css${scriptUrl.search || ''}`;
const ASSET_QUERY = scriptUrl.search || '';
// own:hub-address
const USER_HUB_URL = 'https://auth.re8ch.com/';
// own:end

const STORAGE_KEYS = {
  theme: 're8ch-product-theme',
  accessibility: 're8ch-accessibility',
  localeChoice: 're8ch-locale-choice',
  localeManual: 're8ch-locale-manual',
  // own:session-key
  goTrueSession: 're8ch.gotrue.session.v1',
  // own:end
};

// own:session-names
const USER_HUB_ORIGIN = new URL(USER_HUB_URL).origin;
const GO_TRUE_MESSAGE_TYPE = 're8ch-gotrue-session';
const GO_TRUE_CHANNEL = 're8ch-gotrue-session';
// own:end

// own:routes
const SITE_ROUTES = {
  "public-edge": {
    "en": {
      "home": "/en/",
      "links": [
        {
          "label": "Selector",
          "href": "/en/#selector"
        },
        {
          "label": "Components",
          "href": "/en/#components"
        },
        {
          "label": "Boundaries",
          "href": "/en/#boundaries"
        },
        {
          "label": "Install",
          "href": "/en/#install"
        },
        {
          "label": "Wiki",
          "href": "/wiki/"
        },
        {
          "label": "Community",
          "href": "/community/"
        }
      ]
    },
    "zh-CN": {
      "home": "/zh-CN/",
      "links": [
        {
          "label": "选择器",
          "href": "/zh-CN/#selector"
        },
        {
          "label": "组件",
          "href": "/zh-CN/#components"
        },
        {
          "label": "边界",
          "href": "/zh-CN/#boundaries"
        },
        {
          "label": "安装",
          "href": "/zh-CN/#install"
        },
        {
          "label": "Wiki",
          "href": "/wiki/"
        },
        {
          "label": "社区",
          "href": "/community/"
        }
      ]
    }
  },
  "advfab": {
    "en": {
      "home": "/",
      "links": [
        {
          "label": "Evidence",
          "href": "/#evidence"
        },
        {
          "label": "Questions",
          "href": "/#questions"
        },
        {
          "label": "Boundaries",
          "href": "/#boundaries"
        },
        {
          "label": "Install",
          "href": "/#install"
        },
        {
          "label": "Wiki",
          "href": "/handbook/"
        },
        {
          "label": "Community",
          "href": "/community/"
        },
        {
          "label": "Snapshot",
          "href": "/snapshot/"
        }
      ]
    },
    "zh-CN": {
      "home": "/zh-CN/",
      "links": [
        {
          "label": "证据",
          "href": "/zh-CN/#evidence"
        },
        {
          "label": "问题",
          "href": "/zh-CN/#questions"
        },
        {
          "label": "边界",
          "href": "/zh-CN/#boundaries"
        },
        {
          "label": "安装",
          "href": "/zh-CN/#install"
        },
        {
          "label": "Wiki",
          "href": "/handbook/"
        },
        {
          "label": "社区",
          "href": "/community/"
        },
        {
          "label": "快照",
          "href": "/zh-CN/snapshot/"
        }
      ]
    }
  },
  "among-clusters": {
    "en": {
      "home": "/en/",
      "links": [
        {
          "label": "Handshake",
          "href": "/en/#handshake"
        },
        {
          "label": "Trust model",
          "href": "/en/#trust"
        },
        {
          "label": "Components",
          "href": "/en/#components"
        },
        {
          "label": "Install",
          "href": "/en/#install"
        },
        {
          "label": "Wiki",
          "href": "/wiki/"
        },
        {
          "label": "Community",
          "href": "/community/"
        }
      ]
    },
    "zh-CN": {
      "home": "/zh-CN/",
      "links": [
        {
          "label": "握手",
          "href": "/zh-CN/#handshake"
        },
        {
          "label": "信任模型",
          "href": "/zh-CN/#trust"
        },
        {
          "label": "组件",
          "href": "/zh-CN/#components"
        },
        {
          "label": "安装",
          "href": "/zh-CN/#install"
        },
        {
          "label": "Wiki",
          "href": "/wiki/"
        },
        {
          "label": "社区",
          "href": "/community/"
        }
      ]
    }
  }
};
// own:end

// own:products
// portfolio:begin generated by scripts/sync-portfolio.mjs from dist/portfolio/v1/web.json
const PORTFOLIO_PRODUCTS = {
  "re8ch": {
    "label": "RE8CH",
    "href": "https://www.re8ch.com/",
    "icon": "SVG/logo.svg",
    "color": "#2563eb"
  },
  "cluster": {
    "label": "Pillars Cloud",
    "href": "https://pilrs.org/",
    "icon": "PRODUCTS/pillars-cloud/PNG/icon-64.png",
    "color": "#155eef"
  },
  "observable": {
    "label": "Siren (Observability Tools)",
    "href": "https://srn.observer/",
    "icon": "PRODUCTS/siren/PNG/icon-64.png",
    "color": "#f04438"
  },
  "registry-image": {
    "label": "Strata Silica",
    "href": "https://stsil.com/",
    "icon": "PRODUCTS/strata-silica/PNG/icon-64.png",
    "color": "#12b76a"
  },
  "8iops": {
    "label": "8i",
    "href": "https://8i.fyi/",
    "icon": "PRODUCTS/8iops/SVG/icon.svg",
    "color": "#f55b12"
  },
  "biziops": {
    "label": "Biziops",
    "href": "https://bzops.net/",
    "icon": "PRODUCTS/biziops/SVG/icon.svg",
    "color": "#167ee4"
  },
  "phonaid": {
    "label": "Phonaid",
    "href": "https://phonaid.com/",
    "icon": "PRODUCTS/phonaid/SVG/icon.svg",
    "color": "#8b5cf6"
  },
  "advfab": {
    "label": "AdvFab",
    "href": "https://advfab.org/",
    "icon": "PRODUCTS/advfab/SVG/icon.svg",
    "color": "#0d9488"
  },
  "among-clusters": {
    "label": "Among Clusters",
    "href": "https://amocls.org/",
    "icon": "PRODUCTS/among-clusters/SVG/icon.svg",
    "color": "#6d5dfc"
  },
  "public-edge": {
    "label": "Public Edge",
    "href": "https://pbedge.org/",
    "icon": "PRODUCTS/public-edge/SVG/icon.svg",
    "color": "#e0700b"
  },
  "bifurcate": {
    "label": "Bifurcate",
    "href": "https://bifurc.org/",
    "icon": "PRODUCTS/bifurcate/SVG/icon.svg",
    "color": "#07856f"
  },
  "aesthete": {
    "label": "Aesthete",
    "href": "https://aesthete.re8ch.com/",
    "icon": "PRODUCTS/aesthete/SVG/icon.svg",
    "color": "#d6a23e"
  },
  "anycam": {
    "label": "Anycam",
    "href": "https://anycam.re8ch.com/",
    "icon": "PRODUCTS/anycam/SVG/icon.svg",
    "color": "#16a34a"
  },
  "anysite": {
    "label": "AnySite",
    "href": "https://anysiteonearth.re8ch.com/",
    "icon": "PRODUCTS/anysiteonearth/SVG/icon.svg",
    "color": "#14b8c4"
  },
  "compocv": {
    "label": "CompoCV",
    "href": "https://compocv.re8ch.com/",
    "icon": "PRODUCTS/compocv/PNG/icon-64.png",
    "color": "#a67c00"
  },
  "ledger": {
    "label": "Ledger",
    "href": "https://ledger.re8ch.com/",
    "icon": "PRODUCTS/lizhang-ledger/SVG/icon.svg",
    "color": "#2563eb"
  }
};
// portfolio:end

const PRODUCT_CONFIG = {
  ...PORTFOLIO_PRODUCTS,
  registry: PORTFOLIO_PRODUCTS['registry-image'],
  'user-hub': { label: 'User Hub', href: 'https://auth.re8ch.com', icon: 'PRODUCTS/user-hub/SVG/icon.svg', color: '#0a7fbe' },
};
// own:end

// own:links
const DEFAULT_LINKS = {
  re8ch: [
    { label: { zh: '首页', en: 'Home' }, href: '/home' },
    { label: { zh: '关于', en: 'About' }, href: '/about' },
    { label: { zh: '咨询服务', en: 'Consulting' }, href: '/consulting' },
    { label: { zh: '反馈', en: 'Feedback' }, href: '/feedback' },
  ],
  product: [
    { label: 'Metrics', href: '#metrics' },
    { label: 'Workflow', href: '#workflow' },
    { label: 'Live Case', href: '#live' },
  ],
};
// own:end

const DEFAULT_LANGUAGES = [
  { label: '中文', value: 'zh-CN', href: '/' },
  { label: 'EN', value: 'en', href: '/' },
];

const GLOBAL_LANGUAGE_CATALOG = [
  { locale: 'en', label: 'English', nativeLabel: 'English', scriptIcon: 'Aa', aliases: ['en-US', 'en-GB'] },
  { locale: 'zh-CN', label: 'Chinese Simplified', nativeLabel: '简体中文', scriptIcon: '简', aliases: ['zh', 'zh-Hans', 'zh-Hans-CN'] },
  { locale: 'zh-Hant', label: 'Chinese Traditional', nativeLabel: '繁體中文', scriptIcon: '繁', aliases: ['zh-TW', 'zh-HK', 'zh-MO'] },
  { locale: 'es', label: 'Spanish', nativeLabel: 'Español', scriptIcon: 'Ñ', aliases: ['es-ES', 'es-MX', 'es-419'] },
  { locale: 'ar', label: 'Arabic', nativeLabel: 'العربية', scriptIcon: 'ع' },
  { locale: 'hi', label: 'Hindi', nativeLabel: 'हिन्दी', scriptIcon: 'दे' },
  { locale: 'pt', label: 'Portuguese', nativeLabel: 'Português', scriptIcon: 'Ç', aliases: ['pt-BR', 'pt-PT'] },
  { locale: 'fr', label: 'French', nativeLabel: 'Français', scriptIcon: 'É' },
  { locale: 'de', label: 'German', nativeLabel: 'Deutsch', scriptIcon: 'Ä' },
  { locale: 'ja', label: 'Japanese', nativeLabel: '日本語', scriptIcon: 'あ' },
  { locale: 'ru', label: 'Russian', nativeLabel: 'Русский', scriptIcon: 'Я' },
  { locale: 'ko', label: 'Korean', nativeLabel: '한국어', scriptIcon: '한' },
  { locale: 'id', label: 'Indonesian', nativeLabel: 'Indonesia', scriptIcon: 'Id' },
  { locale: 'tr', label: 'Turkish', nativeLabel: 'Türkçe', scriptIcon: 'Ü' },
  { locale: 'it', label: 'Italian', nativeLabel: 'Italiano', scriptIcon: 'It' },
  { locale: 'nl', label: 'Dutch', nativeLabel: 'Nederlands', scriptIcon: 'Ĳ' },
  { locale: 'pl', label: 'Polish', nativeLabel: 'Polski', scriptIcon: 'Ł' },
  { locale: 'vi', label: 'Vietnamese', nativeLabel: 'Tiếng Việt', scriptIcon: 'Vi' },
  { locale: 'th', label: 'Thai', nativeLabel: 'ไทย', scriptIcon: 'ก' },
  { locale: 'fa', label: 'Persian', nativeLabel: 'فارسی', scriptIcon: 'فا' },
  { locale: 'ur', label: 'Urdu', nativeLabel: 'اردو', scriptIcon: 'ارد' },
  { locale: 'bn', label: 'Bengali', nativeLabel: 'বাংলা', scriptIcon: 'ব' },
  { locale: 'ms', label: 'Malay', nativeLabel: 'Melayu', scriptIcon: 'Ms' },
  { locale: 'fil', label: 'Filipino', nativeLabel: 'Filipino', scriptIcon: 'Fi' },
  { locale: 'sw', label: 'Swahili', nativeLabel: 'Kiswahili', scriptIcon: 'Sw' },
  { locale: 'ha', label: 'Hausa', nativeLabel: 'Hausa', scriptIcon: 'Ha' },
  { locale: 'he', label: 'Hebrew', nativeLabel: 'עברית', scriptIcon: 'ע' },
  { locale: 'el', label: 'Greek', nativeLabel: 'Ελληνικά', scriptIcon: 'Ω' },
  { locale: 'cs', label: 'Czech', nativeLabel: 'Čeština', scriptIcon: 'Č' },
  { locale: 'sv', label: 'Swedish', nativeLabel: 'Svenska', scriptIcon: 'Å' },
  { locale: 'uk', label: 'Ukrainian', nativeLabel: 'Українська', scriptIcon: 'Ї' },
];

const DEFAULT_GLASS_OPACITY = 0.78;
const GLASS_OPACITY_MIN = 0.1;
const GLASS_OPACITY_MAX = 0.9;
const GLASS_OPACITY_STEP = 0.01;

const NAVIGATOR_UI_COPY = {
  en: {
    menu: 'Menu',
    language: 'Language',
    theme: 'Theme',
    darkTheme: 'Dark theme',
    autoTheme: 'Match system theme',
    lightTheme: 'Light theme',
    accessibility: 'Accessibility',
    accessibilitySettings: 'Accessibility quick settings',
    reduceMotion: 'Reduce Motion',
    highContrast: 'High Contrast',
    largerText: 'Larger Text',
    glass: 'Glass',
    glassOpacity: 'Glass opacity',
  },
  'zh-CN': { menu: '菜单', language: '语言', theme: '主题', darkTheme: '深色主题', autoTheme: '自动主题', lightTheme: '浅色主题', accessibility: '无障碍', accessibilitySettings: '无障碍快捷设置', reduceMotion: '减少动态效果', highContrast: '高对比度', largerText: '更大文字', glass: '玻璃', glassOpacity: '玻璃透明度' },
  'zh-TW': { menu: '選單', language: '語言', theme: '主題', darkTheme: '深色主題', autoTheme: '自動主題', lightTheme: '淺色主題', accessibility: '無障礙', accessibilitySettings: '無障礙快捷設定', reduceMotion: '減少動態效果', highContrast: '高對比度', largerText: '更大文字', glass: '玻璃', glassOpacity: '玻璃透明度' },
  es: { menu: 'Menú', language: 'Idioma', theme: 'Tema', darkTheme: 'Tema oscuro', autoTheme: 'Tema automático', lightTheme: 'Tema claro', accessibility: 'Accesibilidad', accessibilitySettings: 'Ajustes rápidos de accesibilidad', reduceMotion: 'Reducir movimiento', highContrast: 'Alto contraste', largerText: 'Texto más grande', glass: 'Cristal', glassOpacity: 'Opacidad del cristal' },
  ar: { menu: 'القائمة', language: 'اللغة', theme: 'السمة', darkTheme: 'السمة الداكنة', autoTheme: 'السمة التلقائية', lightTheme: 'السمة الفاتحة', accessibility: 'إمكانية الوصول', accessibilitySettings: 'إعدادات إمكانية الوصول السريعة', reduceMotion: 'تقليل الحركة', highContrast: 'تباين عال', largerText: 'نص أكبر', glass: 'زجاج', glassOpacity: 'شفافية الزجاج' },
  hi: { menu: 'मेनू', language: 'भाषा', theme: 'थीम', darkTheme: 'डार्क थीम', autoTheme: 'ऑटो थीम', lightTheme: 'लाइट थीम', accessibility: 'एक्सेसिबिलिटी', accessibilitySettings: 'एक्सेसिबिलिटी त्वरित सेटिंग्स', reduceMotion: 'मोशन कम करें', highContrast: 'हाई कॉन्ट्रास्ट', largerText: 'बड़ा टेक्स्ट', glass: 'ग्लास', glassOpacity: 'ग्लास अपारदर्शिता' },
  'pt-BR': { menu: 'Menu', language: 'Idioma', theme: 'Tema', darkTheme: 'Tema escuro', autoTheme: 'Tema automático', lightTheme: 'Tema claro', accessibility: 'Acessibilidade', accessibilitySettings: 'Ajustes rápidos de acessibilidade', reduceMotion: 'Reduzir movimento', highContrast: 'Alto contraste', largerText: 'Texto maior', glass: 'Vidro', glassOpacity: 'Opacidade do vidro' },
  bn: { menu: 'মেনু', language: 'ভাষা', theme: 'থিম', darkTheme: 'ডার্ক থিম', autoTheme: 'অটো থিম', lightTheme: 'লাইট থিম', accessibility: 'অ্যাক্সেসিবিলিটি', accessibilitySettings: 'অ্যাক্সেসিবিলিটি দ্রুত সেটিংস', reduceMotion: 'মোশন কমান', highContrast: 'উচ্চ কনট্রাস্ট', largerText: 'বড় লেখা', glass: 'গ্লাস', glassOpacity: 'গ্লাস অপাসিটি' },
  ru: { menu: 'Меню', language: 'Язык', theme: 'Тема', darkTheme: 'Темная тема', autoTheme: 'Авто тема', lightTheme: 'Светлая тема', accessibility: 'Доступность', accessibilitySettings: 'Быстрые настройки доступности', reduceMotion: 'Меньше движения', highContrast: 'Высокий контраст', largerText: 'Крупный текст', glass: 'Стекло', glassOpacity: 'Прозрачность стекла' },
  ja: { menu: 'メニュー', language: '言語', theme: 'テーマ', darkTheme: 'ダークテーマ', autoTheme: '自動テーマ', lightTheme: 'ライトテーマ', accessibility: 'アクセシビリティ', accessibilitySettings: 'アクセシビリティ設定', reduceMotion: '動きを減らす', highContrast: '高コントラスト', largerText: '大きな文字', glass: 'ガラス', glassOpacity: 'ガラスの透明度' },
  fr: { menu: 'Menu', language: 'Langue', theme: 'Thème', darkTheme: 'Thème sombre', autoTheme: 'Thème automatique', lightTheme: 'Thème clair', accessibility: 'Accessibilité', accessibilitySettings: 'Réglages rapides d’accessibilité', reduceMotion: 'Réduire les animations', highContrast: 'Contraste élevé', largerText: 'Texte plus grand', glass: 'Verre', glassOpacity: 'Opacité du verre' },
  de: { menu: 'Menü', language: 'Sprache', theme: 'Design', darkTheme: 'Dunkles Design', autoTheme: 'Automatisches Design', lightTheme: 'Helles Design', accessibility: 'Barrierefreiheit', accessibilitySettings: 'Schnelleinstellungen für Barrierefreiheit', reduceMotion: 'Bewegung reduzieren', highContrast: 'Hoher Kontrast', largerText: 'Größerer Text', glass: 'Glas', glassOpacity: 'Glas-Deckkraft' },
  ko: { menu: '메뉴', language: '언어', theme: '테마', darkTheme: '다크 테마', autoTheme: '자동 테마', lightTheme: '라이트 테마', accessibility: '접근성', accessibilitySettings: '접근성 빠른 설정', reduceMotion: '동작 줄이기', highContrast: '고대비', largerText: '큰 글자', glass: '글래스', glassOpacity: '글래스 투명도' },
  id: { menu: 'Menu', language: 'Bahasa', theme: 'Tema', darkTheme: 'Tema gelap', autoTheme: 'Tema otomatis', lightTheme: 'Tema terang', accessibility: 'Aksesibilitas', accessibilitySettings: 'Pengaturan cepat aksesibilitas', reduceMotion: 'Kurangi gerakan', highContrast: 'Kontras tinggi', largerText: 'Teks lebih besar', glass: 'Kaca', glassOpacity: 'Opasitas kaca' },
  tr: { menu: 'Menü', language: 'Dil', theme: 'Tema', darkTheme: 'Koyu tema', autoTheme: 'Otomatik tema', lightTheme: 'Açık tema', accessibility: 'Erişilebilirlik', accessibilitySettings: 'Erişilebilirlik hızlı ayarları', reduceMotion: 'Hareketi azalt', highContrast: 'Yüksek kontrast', largerText: 'Daha büyük metin', glass: 'Cam', glassOpacity: 'Cam opaklığı' },
  vi: { menu: 'Menu', language: 'Ngôn ngữ', theme: 'Giao diện', darkTheme: 'Giao diện tối', autoTheme: 'Giao diện tự động', lightTheme: 'Giao diện sáng', accessibility: 'Trợ năng', accessibilitySettings: 'Cài đặt trợ năng nhanh', reduceMotion: 'Giảm chuyển động', highContrast: 'Tương phản cao', largerText: 'Chữ lớn hơn', glass: 'Kính', glassOpacity: 'Độ mờ kính' },
  it: { menu: 'Menu', language: 'Lingua', theme: 'Tema', darkTheme: 'Tema scuro', autoTheme: 'Tema automatico', lightTheme: 'Tema chiaro', accessibility: 'Accessibilità', accessibilitySettings: 'Impostazioni rapide di accessibilità', reduceMotion: 'Riduci movimento', highContrast: 'Contrasto elevato', largerText: 'Testo più grande', glass: 'Vetro', glassOpacity: 'Opacità del vetro' },
  fa: { menu: 'منو', language: 'زبان', theme: 'پوسته', darkTheme: 'پوسته تیره', autoTheme: 'پوسته خودکار', lightTheme: 'پوسته روشن', accessibility: 'دسترس‌پذیری', accessibilitySettings: 'تنظیمات سریع دسترس‌پذیری', reduceMotion: 'کاهش حرکت', highContrast: 'کنتراست بالا', largerText: 'متن بزرگ‌تر', glass: 'شیشه', glassOpacity: 'شفافیت شیشه' },
  ur: { menu: 'مینو', language: 'زبان', theme: 'تھیم', darkTheme: 'ڈارک تھیم', autoTheme: 'آٹو تھیم', lightTheme: 'لائٹ تھیم', accessibility: 'رسائی', accessibilitySettings: 'رسائی کی فوری ترتیبات', reduceMotion: 'حرکت کم کریں', highContrast: 'زیادہ کنٹراسٹ', largerText: 'بڑا متن', glass: 'شیشہ', glassOpacity: 'شیشے کی شفافیت' },
  th: { menu: 'เมนู', language: 'ภาษา', theme: 'ธีม', darkTheme: 'ธีมมืด', autoTheme: 'ธีมอัตโนมัติ', lightTheme: 'ธีมสว่าง', accessibility: 'การช่วยการเข้าถึง', accessibilitySettings: 'ตั้งค่าการช่วยการเข้าถึงด่วน', reduceMotion: 'ลดการเคลื่อนไหว', highContrast: 'คอนทราสต์สูง', largerText: 'ข้อความใหญ่ขึ้น', glass: 'กระจก', glassOpacity: 'ความทึบของกระจก' },
  pl: { menu: 'Menu', language: 'Język', theme: 'Motyw', darkTheme: 'Ciemny motyw', autoTheme: 'Automatyczny motyw', lightTheme: 'Jasny motyw', accessibility: 'Dostępność', accessibilitySettings: 'Szybkie ustawienia dostępności', reduceMotion: 'Ogranicz ruch', highContrast: 'Wysoki kontrast', largerText: 'Większy tekst', glass: 'Szkło', glassOpacity: 'Przezroczystość szkła' },
  nl: { menu: 'Menu', language: 'Taal', theme: 'Thema', darkTheme: 'Donker thema', autoTheme: 'Automatisch thema', lightTheme: 'Licht thema', accessibility: 'Toegankelijkheid', accessibilitySettings: 'Snelle toegankelijkheidsinstellingen', reduceMotion: 'Minder beweging', highContrast: 'Hoog contrast', largerText: 'Grotere tekst', glass: 'Glas', glassOpacity: 'Glasdekking' },
  sw: { menu: 'Menyu', language: 'Lugha', theme: 'Mandhari', darkTheme: 'Mandhari meusi', autoTheme: 'Mandhari ya moja kwa moja', lightTheme: 'Mandhari meupe', accessibility: 'Ufikiaji', accessibilitySettings: 'Mipangilio ya haraka ya ufikiaji', reduceMotion: 'Punguza mwendo', highContrast: 'Utofautishaji mkubwa', largerText: 'Maandishi makubwa', glass: 'Kioo', glassOpacity: 'Uwazi wa kioo' },
  ms: { menu: 'Menu', language: 'Bahasa', theme: 'Tema', darkTheme: 'Tema gelap', autoTheme: 'Tema automatik', lightTheme: 'Tema cerah', accessibility: 'Kebolehcapaian', accessibilitySettings: 'Tetapan pantas kebolehcapaian', reduceMotion: 'Kurangkan gerakan', highContrast: 'Kontras tinggi', largerText: 'Teks lebih besar', glass: 'Kaca', glassOpacity: 'Kelegapan kaca' },
  fil: { menu: 'Menu', language: 'Wika', theme: 'Tema', darkTheme: 'Madilim na tema', autoTheme: 'Awtomatikong tema', lightTheme: 'Maliwanag na tema', accessibility: 'Pagiging naa-access', accessibilitySettings: 'Mabilisang setting sa accessibility', reduceMotion: 'Bawasan ang galaw', highContrast: 'Mataas na contrast', largerText: 'Mas malaking text', glass: 'Salamin', glassOpacity: 'Opacity ng salamin' },
  uk: { menu: 'Меню', language: 'Мова', theme: 'Тема', darkTheme: 'Темна тема', autoTheme: 'Автоматична тема', lightTheme: 'Світла тема', accessibility: 'Доступність', accessibilitySettings: 'Швидкі налаштування доступності', reduceMotion: 'Менше руху', highContrast: 'Високий контраст', largerText: 'Більший текст', glass: 'Скло', glassOpacity: 'Прозорість скла' },
  he: { menu: 'תפריט', language: 'שפה', theme: 'ערכת נושא', darkTheme: 'ערכת נושא כהה', autoTheme: 'ערכת נושא אוטומטית', lightTheme: 'ערכת נושא בהירה', accessibility: 'נגישות', accessibilitySettings: 'הגדרות נגישות מהירות', reduceMotion: 'הפחתת תנועה', highContrast: 'ניגודיות גבוהה', largerText: 'טקסט גדול יותר', glass: 'זכוכית', glassOpacity: 'אטימות זכוכית' },
  ha: {"menu": "Jerin zaɓuɓɓuka", "language": "Harshe", "theme": "Jigo", "darkTheme": "Jigo mai duhu", "autoTheme": "Bi jigon na’ura", "lightTheme": "Jigo mai haske", "accessibility": "Sauƙin amfani", "accessibilitySettings": "Saitunan sauƙin amfani na gaggawa", "reduceMotion": "Rage motsi", "highContrast": "Ƙara bambancin launi", "largerText": "Girman rubutu", "glass": "Gilashi", "glassOpacity": "Matakin rashin ganin ta cikin gilashi"},
  el: {"menu": "Μενού", "language": "Γλώσσα", "theme": "Θέμα", "darkTheme": "Σκούρο θέμα", "autoTheme": "Θέμα συστήματος", "lightTheme": "Ανοιχτό θέμα", "accessibility": "Προσβασιμότητα", "accessibilitySettings": "Γρήγορες ρυθμίσεις προσβασιμότητας", "reduceMotion": "Μείωση κίνησης", "highContrast": "Υψηλή αντίθεση", "largerText": "Μεγαλύτερο κείμενο", "glass": "Γυαλί", "glassOpacity": "Αδιαφάνεια γυαλιού"},
  cs: {"menu": "Nabídka", "language": "Jazyk", "theme": "Motiv", "darkTheme": "Tmavý motiv", "autoTheme": "Podle systému", "lightTheme": "Světlý motiv", "accessibility": "Přístupnost", "accessibilitySettings": "Rychlé nastavení přístupnosti", "reduceMotion": "Omezit pohyb", "highContrast": "Vysoký kontrast", "largerText": "Větší text", "glass": "Sklo", "glassOpacity": "Neprůhlednost skla"},
  sv: {"menu": "Meny", "language": "Språk", "theme": "Tema", "darkTheme": "Mörkt tema", "autoTheme": "Följ systemtemat", "lightTheme": "Ljust tema", "accessibility": "Tillgänglighet", "accessibilitySettings": "Snabbinställningar för tillgänglighet", "reduceMotion": "Minska rörelser", "highContrast": "Hög kontrast", "largerText": "Större text", "glass": "Glas", "glassOpacity": "Glasets opacitet"},
};

function escapeHtml(value) {
  return String(value ?? '')
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;');
}

function parseJsonAttribute(value, fallback) {
  if (!value) return fallback;
  try {
    const parsed = JSON.parse(value);
    return Array.isArray(parsed) ? parsed : fallback;
  } catch {
    return fallback;
  }
}

function clampNumber(value, min, max, fallback) {
  const number = Number(value);
  if (!Number.isFinite(number)) return fallback;
  return Math.min(max, Math.max(min, number));
}

function snapNumber(value, step) {
  return Math.round(value / step) * step;
}

function clampGlassOpacity(value, fallback = DEFAULT_GLASS_OPACITY) {
  if (value == null || value === '') return fallback;
  return clampNumber(snapNumber(Number(value), GLASS_OPACITY_STEP), GLASS_OPACITY_MIN, GLASS_OPACITY_MAX, fallback);
}


function localeKey(value) {
  return String(value || '').trim().replaceAll('_', '-').toLowerCase();
}

function languageValue(language) {
  return typeof language === 'string' ? language : (language?.locale || language?.value || language?.label || '');
}

function languageMatches(catalogLanguage, supportedLanguage) {
  const supported = localeKey(languageValue(supportedLanguage));
  if (!supported) return false;
  const keys = [catalogLanguage.locale, ...(catalogLanguage.aliases || [])].map(localeKey);
  return keys.includes(supported);
}

function resolveLanguages(catalog, supported, locale, mode) {
  const normalized = localeKey(locale);
  const supportedWithCatalog = supported.map((language) => {
    const catalogLanguage = catalog.find((item) => languageMatches(item, language));
    return {
      ...(catalogLanguage || {}),
      ...(typeof language === 'string' ? {} : language),
      locale: languageValue(language),
      enabled: true,
    };
  });

  if (mode === 'available') return supportedWithCatalog;

  return catalog.map((language) => {
    const supportedLanguage = supported.find((item) => languageMatches(language, item));
    const enabled = Boolean(supportedLanguage?.href);
    return {
      ...language,
      ...(supportedLanguage || {}),
      locale: language.locale,
      selected: [language.locale, ...(language.aliases || [])].map(localeKey).includes(normalized),
      enabled,
    };
  });
}

function mergeConfig() {
  return {
    products: { ...PRODUCT_CONFIG, ...(window.RE8CH_NAVIGATOR_CONFIG?.products || {}) },
    links: window.RE8CH_NAVIGATOR_CONFIG?.links || {},
    languages: window.RE8CH_NAVIGATOR_CONFIG?.languages || null,
    languageCatalog: window.RE8CH_NAVIGATOR_CONFIG?.languageCatalog || GLOBAL_LANGUAGE_CATALOG,
    extraActions: window.RE8CH_NAVIGATOR_CONFIG?.extraActions || {},
  };
}

function normalizeNavigatorLocale(locale) {
  const normalized = localeKey(locale || document.documentElement.lang || 'en');
  if (!normalized) return 'en';
  if (['zh', 'zh-cn', 'zh-hans', 'zh-hans-cn'].includes(normalized)) return 'zh-CN';
  if (['zh-tw', 'zh-hant', 'zh-hant-tw', 'zh-hk', 'zh-mo'].includes(normalized)) return 'zh-TW';
  if (normalized === 'pt' || normalized.startsWith('pt-')) return 'pt-BR';
  return Object.keys(NAVIGATOR_UI_COPY).find((key) => localeKey(key) === normalized)
    || Object.keys(NAVIGATOR_UI_COPY).find((key) => key === normalized.split('-')[0])
    || normalized;
}

function localizedValue(label, locale) {
  if (!label || typeof label !== 'object') return label || '';
  const normalized = normalizeNavigatorLocale(locale);
  const language = localeKey(normalized).split('-')[0];
  const candidates = [normalized, localeKey(normalized), language];

  for (const candidate of candidates) {
    if (Object.prototype.hasOwnProperty.call(label, candidate)) return label[candidate];
  }

  const matchingKey = Object.keys(label).find((key) => candidates.includes(localeKey(key)));
  if (matchingKey) return label[matchingKey];
  if (language === 'zh' && label.zh) return label.zh;
  if (language === 'pt' && label.pt) return label.pt;
  return label.en || label.zh || Object.values(label).find((value) => typeof value === 'string') || '';
}

const SIGN_IN_LABELS = {
  en: 'Sign in', 'zh-CN': '登录', 'zh-TW': '登入', es: 'Iniciar sesión', ar: 'تسجيل الدخول', hi: 'साइन इन करें', 'pt-BR': 'Entrar', bn: 'সাইন ইন', ru: 'Войти', ja: 'ログイン', fr: 'Se connecter', de: 'Anmelden', ko: '로그인', id: 'Masuk', tr: 'Giriş yap', vi: 'Đăng nhập', it: 'Accedi', fa: 'ورود', ur: 'سائن ان', th: 'เข้าสู่ระบบ', pl: 'Zaloguj się', nl: 'Inloggen', sw: 'Ingia', ms: 'Log masuk', fil: 'Mag-sign in', uk: 'Увійти', he: 'כניסה',
};

function labelText(label, locale) {
  return localizedValue(label, locale);
}

function uiCopy(locale) {
  return {
    ...NAVIGATOR_UI_COPY.en,
    ...(NAVIGATOR_UI_COPY[normalizeNavigatorLocale(locale)] || {}),
  };
}

// own:product-alias
function normalizeProductId(id) {
  if (id === 'image') return 'registry-image';
  if (id === 'registry') return 'registry-image';
  if (id === 'earth') return 'anysite';
  if (id === 'userhub' || id === 'auth') return 'user-hub';
  return id || 're8ch';
}
// own:end

function resolveThemePreference(value) {
  if (value === 'system') return 'auto';
  return value === 'light' || value === 'dark' || value === 'auto' ? value : 'auto';
}

const SYSTEM_LIGHT_QUERY = '(prefers-color-scheme: light)';

function systemThemeQuery() {
  return typeof matchMedia === 'function' ? matchMedia(SYSTEM_LIGHT_QUERY) : null;
}

// `auto` follows the operating system / browser colour scheme.
function resolveTheme(preference) {
  if (preference === 'light' || preference === 'dark') return preference;
  return systemThemeQuery()?.matches ? 'light' : 'dark';
}

function readAccessibility() {
  try {
    const data = JSON.parse(localStorage.getItem(STORAGE_KEYS.accessibility) || '{}');
    return {
      reduceMotion: Boolean(data.reduceMotion),
      highContrast: Boolean(data.highContrast),
      largerText: Boolean(data.largerText),
      glassOpacity: clampGlassOpacity(data.glassOpacity),
    };
  } catch {
    return { reduceMotion: false, highContrast: false, largerText: false, glassOpacity: DEFAULT_GLASS_OPACITY };
  }
}

function writeAccessibility(value) {
  localStorage.setItem(STORAGE_KEYS.accessibility, JSON.stringify(value));
}

// own:identity
function identityFromGoTrueSession(session) {
  const user = session?.user || session?.session?.user;
  if (!user?.id) return null;
  const metadata = user.user_metadata || {};
  return {
    subject: user.id,
    email: user.email || '',
    phone: user.phone || '',
    name: metadata.full_name || metadata.name || '',
    preferredUsername: metadata.user_name || metadata.preferred_username || '',
  };
}
// own:end

function authLabel(identity) {
  return identity?.name || identity?.preferredUsername || identity?.email || identity?.phone || 'Account';
}

function isAuthAction(action, locale) {
  const label = labelText(action.label, locale).trim().toLowerCase();
  return ['sign in', 'log in', 'login', '登录', '登入'].includes(label);
}

// own:sessions
function userHubHref() {
  const url = new URL(USER_HUB_URL);
  url.hash = 'home';
  try {
    const returnTo = new URL(window.location.href);
    if (['http:', 'https:'].includes(returnTo.protocol)) {
      url.searchParams.set('return_to', returnTo.href);
      url.searchParams.set('handoff', 'opener');
    }
  } catch {}
  return url.href;
}

function readGoTrueSession() {
  try {
    const session = JSON.parse(localStorage.getItem(STORAGE_KEYS.goTrueSession) || 'null');
    if (!session?.access_token || !session?.user?.id) return null;
    if (session.expires_at && Number(session.expires_at) * 1000 <= Date.now()) return null;
    return session;
  } catch {
    return null;
  }
}

function writeGoTrueSession(session) {
  try {
    if (session?.access_token && session?.user?.id) localStorage.setItem(STORAGE_KEYS.goTrueSession, JSON.stringify(session));
    else localStorage.removeItem(STORAGE_KEYS.goTrueSession);
  } catch {}
}

// Silent sign-on: a site with no session asks User Hub once, by top-level
// navigation, and gets back a one-time PKCE code, never a token in the URL.
const SSO_CLIENT_ID = '4136db5e-4af2-481b-a982-54e45161a3df';
const SSO_TOKEN_URL = 'https://auth.re8ch.com/auth/v1/oauth/token';
const SSO_USER_URL = 'https://auth.re8ch.com/auth/v1/user';
const SSO_ORIGINS = [
  're8ch.com', 'www.re8ch.com', 'catalog.re8ch.com', 'compocv.re8ch.com', 'cluster.re8ch.com', 'observable.re8ch.com',
  'image.re8ch.com', 'ledger.re8ch.com', 'anysiteonearth.re8ch.com', 'anycam.re8ch.com', 'aesthete.re8ch.com',
  'stsil.com', 'srn.observer', 'pbedge.org', 'amocls.org', 'advfab.org', 'bifurc.org', 'bzops.net', '8i.fyi', 'phonaid.com',
].map((host) => `https://${host}`);
const SSO_PENDING_KEY = 're8ch.sso.pending';
const SSO_QUIET_KEY = 're8ch.sso.quiet-until';
const SSO_QUIET_SECONDS = 6 * 3600;
// Per tab: after one try without a session, stay on the page for a while.
const SSO_PAUSE_KEY = 're8ch.sso.pause-until';
const SSO_PAUSE_SECONDS = 600;
const SSO_ROBOT = /bot|crawl|spider|slurp|preview|lighthouse|headless|facebookexternalhit/i;

const base64url = (bytes) => btoa(String.fromCharCode(...bytes)).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
const sameSiteAsHub = (hostname) => hostname === 're8ch.com' || hostname.endsWith('.re8ch.com');
const hubHint = () => /(?:^|;\s*)re8ch_hub=1(?:;|$)/.test(document.cookie || '');

function silentSignOnAllowed(now = Date.now()) {
  if (!SSO_ORIGINS.includes(location.origin) || window.top !== window) return false;
  if (navigator.webdriver || SSO_ROBOT.test(navigator.userAgent || '')) return false;
  try {
    if (sessionStorage.getItem(SSO_PENDING_KEY)) return false;
    if (Number(sessionStorage.getItem(SSO_PAUSE_KEY) || 0) > now) return false;
    if (sameSiteAsHub(location.hostname)) return hubHint();
    return Number(localStorage.getItem(SSO_QUIET_KEY) || 0) <= now;
  } catch {
    return false;
  }
}

async function startSilentSignOn() {
  const verifier = base64url(crypto.getRandomValues(new Uint8Array(48)));
  const challenge = base64url(new Uint8Array(await crypto.subtle.digest('SHA-256', new TextEncoder().encode(verifier))));
  const state = base64url(crypto.getRandomValues(new Uint8Array(24)));
  sessionStorage.setItem(SSO_PENDING_KEY, JSON.stringify({ verifier, state, back: location.href }));
  localStorage.setItem(SSO_QUIET_KEY, String(Date.now() + SSO_QUIET_SECONDS * 1000));
  const url = new URL(USER_HUB_URL);
  url.search = new URLSearchParams({
    sso: 'silent', client_id: SSO_CLIENT_ID, redirect_uri: `${location.origin}/`, response_type: 'code',
    scope: 'openid profile email', state, code_challenge: challenge, code_challenge_method: 'S256',
  }).toString();
  location.replace(url.href);
}

// Runs on whichever page the site root lands on; returns the session or null,
// or 'leaving' when it navigates back to the page the person started on.
async function finishSilentSignOn() {
  const params = new URLSearchParams(location.search);
  const state = params.get('state');
  if (!state || !(params.has('code') || params.has('error'))) return null;
  let pending = null;
  try { pending = JSON.parse(sessionStorage.getItem(SSO_PENDING_KEY) || 'null'); } catch {}
  if (!pending || pending.state !== state) return null;
  sessionStorage.removeItem(SSO_PENDING_KEY);
  sessionStorage.setItem(SSO_PAUSE_KEY, String(Date.now() + SSO_PAUSE_SECONDS * 1000));
  let session = null;
  if (params.has('code')) {
    try {
      const exchange = () => fetch(SSO_TOKEN_URL, {
        method: 'POST',
        headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
        body: new URLSearchParams({
          grant_type: 'authorization_code', code: params.get('code'), client_id: SSO_CLIENT_ID,
          redirect_uri: `${location.origin}/`, code_verifier: pending.verifier,
        }),
      });
      // No answer at all usually means the request never arrived, so the code is still good.
      const response = await exchange().catch(() => new Promise((done) => setTimeout(done, 800)).then(exchange));
      const token = response.ok ? await response.json() : null;
      if (token?.access_token) {
        const user = await fetch(SSO_USER_URL, { headers: { Authorization: `Bearer ${token.access_token}` } }).then((r) => (r.ok ? r.json() : null));
        // The refresh token is dropped: the site re-asks User Hub when this expires,
        // so signing out there reaches every site within one token lifetime.
        if (user?.id) session = { access_token: token.access_token, token_type: 'bearer', expires_at: Math.floor(Date.now() / 1000) + Number(token.expires_in || 3600), user };
      }
    } catch {}
  }
  if (session) {
    writeGoTrueSession(session);
    localStorage.removeItem(SSO_QUIET_KEY);
    sessionStorage.removeItem(SSO_PAUSE_KEY);
  }
  const back = new URL(pending.back || '/', location.href);
  if (back.origin === location.origin && back.pathname + back.search !== '/') {
    location.replace(back.href);
    return 'leaving';
  }
  for (const key of ['code', 'state', 'error', 'error_description']) params.delete(key);
  history.replaceState(null, '', `${location.pathname}${params.size ? `?${params}` : ''}${location.hash}`);
  return session;
}

let silentSignOn = null;
function runSilentSignOn(mayLeave) {
  silentSignOn ||= (async () => {
    const returned = await finishSilentSignOn();
    if (returned) return returned === 'leaving' ? null : returned;
    if (mayLeave && !readGoTrueSession() && silentSignOnAllowed()) await startSilentSignOn();
    return null;
  })().catch(() => null);
  return silentSignOn;
}

// A site with its own sign-in says who is signed in there, never with which token.
// Returns null where the site has no such service.
async function readSiteSession() {
  try {
    const response = await fetch('/auth/session', { credentials: 'same-origin', cache: 'no-store', headers: { Accept: 'application/json' } });
    const state = response.ok ? await response.json() : null;
    return typeof state?.defaultSource === 'string' ? { source: state.defaultSource, user: state.user?.subject ? state.user : null } : null;
  } catch {
    return null;
  }
}
// own:end

class Re8chNavigator extends HTMLElement {
  static get observedAttributes() {
    return ['product', 'locale', 'theme', 'brand', 'home-href', 'links', 'language-options', 'language-mode', 'extra-actions', 'sticky', 'max-width', 'glass-opacity', 'link-layout'];
  }

  connectedCallback() {
    if (!this.shadowRoot) this.attachShadow({ mode: 'open' });
    this.themePreference = resolveThemePreference(this.getAttribute('theme') || localStorage.getItem(STORAGE_KEYS.theme));
    this.accessibility = readAccessibility();
    this.accessibility.glassOpacity = clampGlassOpacity(this.getAttribute('glass-opacity'), this.accessibility.glassOpacity);
    this.render();
    this.applyTheme(this.themePreference);
    this.applyAccessibility();
    this.systemTheme = systemThemeQuery();
    this.systemThemeHandler = () => {
      if (this.themePreference === 'auto') this.applyTheme('auto');
    };
    this.systemTheme?.addEventListener?.('change', this.systemThemeHandler);
    // own:connect
    // Federated hosts keep bearer credentials in their own server-side session.
    if (this.getAttribute('account-href')) return;
    if (!this.getAttribute('site-account')) return this.connectRe8chSession();
    readSiteSession().then((state) => {
      if (!this.isConnected) return;
      if (!state) return this.connectRe8chSession();
      this.siteSession = state;
      this.render();
    });
    // own:end
  }

  // own:session-methods
  connectRe8chSession() {
    if (location.hostname !== new URL(USER_HUB_URL).hostname) {
      if (sameSiteAsHub(location.hostname) && !hubHint() && readGoTrueSession()) writeGoTrueSession(null);
      runSilentSignOn(this.getAttribute('sign-on') !== 'popup').then((session) => {
        // The host page listens for the same event as after a pop-up sign-in.
        if (session) window.dispatchEvent(new CustomEvent(GO_TRUE_MESSAGE_TYPE, { detail: { session } }));
      });
    }
    const restoredSession = readGoTrueSession();
    this.setSession(restoredSession, { broadcast: false });
    this.goTrueSessionHandler = (event) => this.setSession(event.detail?.session || event.detail || null);
    window.addEventListener('re8ch-gotrue-session', this.goTrueSessionHandler);
    if (restoredSession) {
      this.goTrueRestoreTimer = window.setTimeout(() => {
        window.dispatchEvent(new CustomEvent(GO_TRUE_MESSAGE_TYPE, { detail: { session: restoredSession, restored: true } }));
      }, 0);
    }
    this.goTrueMessageHandler = (event) => {
      if (event.origin !== USER_HUB_ORIGIN || event.data?.type !== GO_TRUE_MESSAGE_TYPE) return;
      window.dispatchEvent(new CustomEvent(GO_TRUE_MESSAGE_TYPE, { detail: { session: event.data.session || null } }));
    };
    window.addEventListener('message', this.goTrueMessageHandler);
    if ('BroadcastChannel' in window) {
      this.goTrueChannel = new window.BroadcastChannel(GO_TRUE_CHANNEL);
      this.goTrueChannel.addEventListener('message', (event) => this.setSession(event.data?.session || null, { broadcast: false }));
    }
  }
  // own:end

  disconnectedCallback() {
    this.abortController?.abort();
    this.systemTheme?.removeEventListener?.('change', this.systemThemeHandler);
    // own:disconnect
    if (this.goTrueRestoreTimer) window.clearTimeout(this.goTrueRestoreTimer);
    if (this.goTrueSessionHandler) {
      window.removeEventListener('re8ch-gotrue-session', this.goTrueSessionHandler);
    }
    if (this.goTrueMessageHandler) window.removeEventListener('message', this.goTrueMessageHandler);
    this.goTrueChannel?.close();
    // own:end
  }

  // own:set-session
  setSession(session, { broadcast = true } = {}) {
    this.goTrueSession = session?.access_token && session?.user?.id ? session : null;
    this.goTrueIdentity = identityFromGoTrueSession(session);
    writeGoTrueSession(this.goTrueSession);
    if (broadcast) this.goTrueChannel?.postMessage({ session: this.goTrueSession });
    if (this.isConnected) this.render();
  }
  // own:end

  attributeChangedCallback(name, oldValue, newValue) {
    // Upgrade callbacks run before connectedCallback, even for connected HTML.
    if (!this.isConnected || !this.accessibility || oldValue === newValue) return;
    if (name === 'theme') {
      if (this.themePreference !== resolveThemePreference(newValue)) this.applyTheme(newValue);
      return;
    }
    this.render();
  }

  get data() {
    const config = mergeConfig();
    const productId = normalizeProductId(this.getAttribute('product'));
    const product = config.products[productId] || config.products.re8ch;
    const locale = this.getAttribute('locale') || document.documentElement.lang || 'en';
    const route = SITE_ROUTES[productId]?.[locale];
    const links = route?.links || parseJsonAttribute(
      this.getAttribute('links'),
      config.links[productId] || (productId === 're8ch' ? DEFAULT_LINKS.re8ch : DEFAULT_LINKS.product)
    );
    const languages = parseJsonAttribute(
      this.getAttribute('language-options'),
      config.languages || DEFAULT_LANGUAGES
    );
    const languageCatalog = config.languageCatalog || GLOBAL_LANGUAGE_CATALOG;
    const languageMode = this.getAttribute('language-mode') === 'available' ? 'available' : 'global';
    const extraActions = parseJsonAttribute(
      this.getAttribute('extra-actions'),
      config.extraActions[productId] || []
    );
    const title = this.getAttribute('brand') || product.label;
    const brand = productId === 're8ch' ? title : title.replace(/^RE8CH\s+/i, '');
    const homeHref = route?.home || this.getAttribute('home-href') || product.href || '/';
    return { productId, product, locale, links, languages, languageCatalog, languageMode, extraActions, brand, homeHref };
  }

  render() {
    if (!this.shadowRoot) this.attachShadow({ mode: 'open' });

    const { productId, product, locale, links, languages, languageCatalog, languageMode, extraActions, brand, homeHref } = this.data;
    const ui = uiCopy(locale);
    // link-layout="tabs": every link in one swipeable strip with a sliding marker, instead of
    // two links plus a menu. Opt-in so products that rely on the menu keep it.
    const tabs = this.getAttribute('link-layout') === 'tabs';
    const sticky = this.getAttribute('sticky') || 'true';
    const maxWidth = this.getAttribute('max-width') || '1240px';
    const activeColor = product.color || '#2563eb';
    const icon = PRODUCT_CONFIG[productId]?.icon || product.icon;
    const iconHref = icon?.startsWith('http') ? icon : `${ASSET_BASE}/${icon}${ASSET_QUERY}`;
    const resolvedLanguages = resolveLanguages(languageCatalog, languages, locale, languageMode);
    // own:account-actions
    const quickActions = extraActions.filter((action) => isAuthAction(action, locale));
    const identity = this.goTrueIdentity || null;
    const accountAction = !quickActions.length ? this.renderUserHubAction(identity) : '';
    const quickAccountAction = !quickActions.length ? this.renderUserHubAction(identity, 're8ch-nav__action re8ch-nav__quick-auth') : '';
    // own:end

    this.setAttribute('data-product', productId);
    this.setAttribute('data-sticky', sticky);
    this.style.setProperty('--re8ch-nav-max-width', maxWidth);
    this.style.setProperty('--re8ch-nav-accent', activeColor);

    this.abortController?.abort();
    this.abortController = new AbortController();

    const markup = `
      <nav class="re8ch-nav" aria-label="${escapeHtml(brand)}">
        <svg width="0" height="0" aria-hidden="true" style="position:absolute">
          <defs>
            <filter id="edge-lens" x="0%" y="0%" width="100%" height="100%" color-interpolation-filters="sRGB">
              <feImage preserveAspectRatio="none" href="data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' width='64' height='30'%3E%3ClinearGradient id='a' x2='0' y2='1'%3E%3Cstop stop-color='%2380ff80'/%3E%3Cstop offset='.13' stop-color='%23808080'/%3E%3Cstop offset='.87' stop-color='%23808080'/%3E%3Cstop offset='1' stop-color='%23800080'/%3E%3C/linearGradient%3E%3Crect width='100%25' height='100%25' fill='url(%23a)'/%3E%3C/svg%3E" result="map"/>
              <feDisplacementMap in="SourceGraphic" in2="map" scale="10" xChannelSelector="R" yChannelSelector="G"/>
            </filter>
          </defs>
        </svg>
        <div class="re8ch-nav__inner">
          <a class="re8ch-nav__brand" href="${escapeHtml(homeHref)}" aria-label="${escapeHtml(brand)}">
            <span class="re8ch-nav__mark"><img src="${escapeHtml(iconHref)}" alt="" decoding="async"></span>
            <strong>${escapeHtml(brand)}</strong>
          </a>
          <div class="re8ch-nav__quick-actions" aria-label="${escapeHtml(ui.accessibilitySettings)}">
            ${quickActions.map((action) => this.renderAction(action, locale, 're8ch-nav__action re8ch-nav__quick-auth')).join('')}
            ${quickAccountAction}
            ${this.renderLanguageMenu(resolvedLanguages, locale, ui, 'language-quick', 're8ch-nav__menu-wrap--quick-language')}
          </div>
          <button class="re8ch-nav__menu" type="button" aria-expanded="false" aria-controls="re8ch-nav-panel">
            <span></span><span></span><span></span>
            <span class="re8ch-nav__sr">${escapeHtml(ui.menu)}</span>
          </button>
          <div class="re8ch-nav__panel" id="re8ch-nav-panel">
            ${tabs ? `<div class="re8ch-nav__links re8ch-nav__tabs" role="navigation">
              <span class="re8ch-nav__tab-ink" aria-hidden="true"></span>
              ${links.map(link => this.renderLink(link, locale)).join('')}
            </div>` : `<div class="re8ch-nav__links">
              ${links.slice(0, 2).map(link => this.renderLink(link, locale)).join('')}
              ${links.length > 2 ? `
                <div class="re8ch-nav__menu-wrap directory">
                  <button class="re8ch-nav__language-button" type="button" data-re8ch-menu-button="directory" aria-expanded="false"><span class="glass-label">${escapeHtml(ui.menu)}</span> <span aria-hidden="true">⌄</span></button>
                  <div class="re8ch-nav__popover directory-panel" data-re8ch-menu="directory">
                    <a href="${escapeHtml(homeHref)}" class="poster">
                      <img alt="" src="${escapeHtml(iconHref)}"><strong>${escapeHtml(brand)} ↗</strong>
                    </a>
                    <div class="directory-links">${links.slice(2).map(link => this.renderLink(link, locale)).join('')}</div>
                  </div>
                </div>` : ''}
            </div>`}
            <div class="re8ch-nav__actions">
              ${extraActions.map((action) => this.renderAction(action, locale)).join('')}
              ${accountAction}
              ${this.renderLanguageMenu(resolvedLanguages, locale, ui)}
              ${this.renderThemeButton(ui)}
              ${this.renderAccessibilityMenu(ui)}
            </div>
          </div>
        </div>
      </nav>`;

    // Keep the loaded stylesheet attached when updating locale or account UI.
    const previousInk = this.tabInkRect();
    const existingNav = this.shadowRoot.querySelector('nav');
    // outerHTML cannot be set on a direct child of a shadow root.
    if (existingNav) {
      const template = document.createElement('template');
      template.innerHTML = markup;
      existingNav.replaceWith(template.content);
    }
    else this.shadowRoot.innerHTML = `<link rel="stylesheet" href="${escapeHtml(CSS_HREF)}">${markup}`;
    this.bindEvents();
    this.bindTabs(previousInk);
    this.syncControlState();
    this.syncFooters();
  }

  tabInkRect() {
    const ink = this.shadowRoot?.querySelector('.re8ch-nav__tab-ink');
    return ink && ink.style.width ? { x: ink.style.getPropertyValue('--x'), w: ink.style.width } : null;
  }

  // The tab strip: the marker slides to the current link (from where it was before a
  // re-render), clicks move it at once, and on touch screens a sideways swipe on the page
  // opens the neighbouring tab.
  bindTabs(from) {
    const strip = this.shadowRoot.querySelector('.re8ch-nav__tabs');
    if (!strip) return;
    const { signal } = this.abortController;
    const ink = strip.querySelector('.re8ch-nav__tab-ink');
    const tabs = () => [...strip.querySelectorAll('a.re8ch-nav__link')];
    const place = (link, animate) => {
      if (!link) { ink.style.opacity = '0'; return; }
      ink.style.transition = animate ? '' : 'none';
      ink.style.opacity = '1';
      ink.style.setProperty('--x', link.offsetLeft + 'px');
      ink.style.width = link.offsetWidth + 'px';
      const left = link.offsetLeft - strip.scrollLeft, right = left + link.offsetWidth;
      if (left < 0 || right > strip.clientWidth) link.scrollIntoView({ block: 'nearest', inline: 'center', behavior: animate ? 'smooth' : 'auto' });
    };
    const current = () => strip.querySelector('a[aria-current="page"]');
    if (from) { ink.style.transition = 'none'; ink.style.opacity = '1'; ink.style.setProperty('--x', from.x); ink.style.width = from.w; }
    requestAnimationFrame(() => requestAnimationFrame(() => place(current(), !!from)));
    strip.addEventListener('click', event => {
      const link = event.target.closest?.('a.re8ch-nav__link');
      if (link) place(link, true);
    }, { signal });
    if (typeof ResizeObserver === 'function') {
      const observer = new ResizeObserver(() => place(current(), false));
      observer.observe(strip);
      signal.addEventListener('abort', () => observer.disconnect(), { once: true });
    }
    // Swipe between tabs: horizontal, decisive, and never when the gesture starts in
    // something that scrolls sideways or takes text.
    // The gesture start lives on the element: the navigator may re-render mid-swipe.
    const scrollsSideways = node => {
      for (let el = node; el && el !== document.body && el !== document.documentElement; el = el.parentElement || el.getRootNode?.().host) {
        if (el.nodeType !== 1) continue;
        if (el.matches?.('input,textarea,select,[contenteditable],dialog[open] *')) return true;
        if (el.scrollWidth > el.clientWidth + 1 && /(auto|scroll)/.test(getComputedStyle(el).overflowX)) return true;
      }
      return false;
    };
    document.addEventListener('touchstart', event => {
      const t = event.touches[0];
      this.swipeStart = event.touches.length === 1 && !scrollsSideways(event.target) ? { x: t.clientX, y: t.clientY, at: performance.now() } : null;
    }, { signal, passive: true });
    document.addEventListener('touchend', event => {
      const start = this.swipeStart;
      if (!start) return;
      const t = event.changedTouches[0], dx = t.clientX - start.x, dy = t.clientY - start.y, quick = performance.now() - start.at < 600;
      this.swipeStart = null;
      if (!quick || Math.abs(dx) < 64 || Math.abs(dx) < Math.abs(dy) * 2) return;
      const list = tabs(), at = list.indexOf(current());
      const next = list[at + (dx < 0 ? 1 : -1)];
      if (at < 0 || !next) return;
      place(next, true);
      next.click();
    }, { signal, passive: true });
  }

  renderLink(link, locale) {
    const label = labelText(link.label, locale);
    const current = link.current ? ' aria-current="page"' : '';
    return `<a class="re8ch-nav__link" href="${escapeHtml(link.href || '#')}"${current}>${escapeHtml(label)}</a>`;
  }

  // own:account
  renderAction(action, locale, className = 're8ch-nav__action') {
    const isAuth = isAuthAction(action, locale);
    const identity = isAuth ? (this.goTrueIdentity || null) : null;
    const label = identity ? authLabel(identity) : labelText(action.label, locale);
    const href = isAuth ? userHubHref() : (action.href || '#');
    const title = identity ? `Signed in as ${authLabel(identity)}` : label;
    const authState = identity ? ' data-auth-state="signed-in"' : '';
    const authTarget = isAuth ? ' target="re8ch-user-hub" rel="opener"' : ` rel="${escapeHtml(action.rel || 'noopener')}"`;
    return `<a class="${escapeHtml(className)}" href="${escapeHtml(href)}"${authTarget} title="${escapeHtml(title)}"${authState}>${escapeHtml(label)}</a>`;
  }

  // The host supplies only verified display data. Never persist the selection or broadcast it.
  setWorkspaceDirectory(directory) {
    const rows = (directory?.organizations || []).filter(row =>
      typeof row.ref === 'string' && /^[a-z0-9][a-z0-9_-]{0,127}$/.test(row.ref));
    const active = rows.find(row => row.ref === directory?.selected);
    const workspace = active ? {
      selected: active.ref, organizations: rows.map(row => ({
        ref: row.ref, label: String(row.label || row.ref), available: row.available !== false
      }))
    } : null;
    if (JSON.stringify(workspace) === JSON.stringify(this.workspace)) return;
    this.workspace = workspace;
    if (this.shadowRoot) this.render();
  }

  renderWorkspace(className) {
    const { selected, organizations } = this.workspace;
    const options = organizations.map(({ref,label,available}) =>
      `<option value="${escapeHtml(ref)}"${ref === selected ? ' selected' : ''}${available ? '' : ' disabled'}>${escapeHtml(label === ref ? ref : label + ' · ' + ref)}</option>`).join('');
    return `<select class="${escapeHtml(className)} re8ch-nav__workspace" data-workspace data-auth-state="signed-in" aria-label="Organization · 当前页面组织">${options}</select>`;
  }

  renderSiteAccount(className) {
    const { source, user } = this.siteSession;
    const href = user ? this.getAttribute('site-account') : `/auth/start?${new URLSearchParams({ source, return_to: location.pathname })}`;
    const label = user ? authLabel(user) : SIGN_IN_LABELS[normalizeNavigatorLocale(this.data.locale)] || SIGN_IN_LABELS.en;
    return `<a class="${escapeHtml(className)}" href="${escapeHtml(new URL(href, location.origin).href)}" title="${escapeHtml(label)}" data-auth-state="${user ? 'signed-in' : 'signed-out'}">${escapeHtml(label)}</a>`;
  }

  renderUserHubAction(identity, className = 're8ch-nav__action') {
    if (this.workspace) return this.renderWorkspace(className);
    if (this.siteSession) return this.renderSiteAccount(className);
    const account = this.getAttribute?.('account-href');
    if (account) {
      const url = new URL(account, document.baseURI);
      if (url.protocol === 'https:') return `<a class="${escapeHtml(className)}" href="${escapeHtml(url.href)}" data-auth-state="signed-out">${escapeHtml(this.getAttribute('account-label') || 'User Hub ↗')}</a>`;
    }
    const label = identity ? authLabel(identity) : 'User Hub';
    const authState = identity ? 'signed-in' : 'signed-out';
    const title = identity ? `User Hub · ${label}` : 'RE8CH User Hub';
    return `<a class="${escapeHtml(className)}" href="${escapeHtml(userHubHref())}" target="re8ch-user-hub" rel="opener" title="${escapeHtml(title)}" data-auth-state="${authState}">${escapeHtml(label)}</a>`;
  }
  // own:end

  renderLanguageMenu(languages, locale, ui, menuName = 'language', extraClassName = '') {
    const normalized = localeKey(locale);
    const active = languages.find((language) => {
      const keys = [language.locale, language.value, ...(language.aliases || [])].map(localeKey);
      return keys.includes(normalized);
    }) || languages.find((language) => language.enabled) || languages[0];
    const activeLabel = (active?.locale || active?.value || locale || 'en').split('-')[0].toUpperCase();
    const items = languages.map((language) => {
      const keys = [language.locale, language.value, ...(language.aliases || [])].map(localeKey);
      const selected = language.selected || keys.includes(normalized);
      const disabled = !language.enabled;
      return `
        <button class="re8ch-nav__language-option" type="button"
          data-language-option="${escapeHtml(language.locale || language.value || '')}"
          data-href="${escapeHtml(language.href || '')}"
          aria-disabled="${disabled ? 'true' : 'false'}"
          ${selected ? 'aria-current="true"' : ''}>
          <span class="re8ch-nav__language-icon" aria-hidden="true">${escapeHtml(language.scriptIcon || 'Aa')}</span>
          <span><strong>${escapeHtml(language.nativeLabel || language.label || language.locale)}</strong><small>${escapeHtml(language.label || language.locale)}</small></span>
        </button>`;
    }).join('');
    return `
      <div class="re8ch-nav__menu-wrap re8ch-nav__menu-wrap--language ${escapeHtml(extraClassName)}">
        <button class="re8ch-nav__language-button" type="button" data-re8ch-menu-button="${escapeHtml(menuName)}" aria-expanded="false" aria-label="${escapeHtml(ui.language)}" title="${escapeHtml(ui.language)}">
          ${this.icon("languages")}<span class="re8ch-nav__locale-label" aria-hidden="true">${escapeHtml(activeLabel)}</span>${this.icon("chevron")}
          <span class="re8ch-nav__sr">${escapeHtml(ui.language)}</span>
        </button>
        <div class="re8ch-nav__popover re8ch-nav__language-menu" data-re8ch-menu="${escapeHtml(menuName)}">
          ${items}
        </div>
      </div>`;
  }

  renderThemeButton(ui) {
    return `
      <div class="re8ch-nav__theme-control" role="group" aria-label="${escapeHtml(ui.theme)}">
        <button class="re8ch-nav__theme-zone re8ch-nav__theme-zone--dark" type="button" data-theme-option="dark" aria-label="${escapeHtml(ui.darkTheme)}" title="${escapeHtml(ui.darkTheme)}"><span class="re8ch-nav__theme-icon" aria-hidden="true">${this.icon('moon')}</span><span class="re8ch-nav__sr">${escapeHtml(ui.darkTheme)}</span></button>
        <button class="re8ch-nav__theme-zone re8ch-nav__theme-zone--auto" type="button" data-theme-option="auto" aria-label="${escapeHtml(ui.autoTheme)}" title="${escapeHtml(ui.autoTheme)}"><span class="re8ch-nav__theme-icon" aria-hidden="true">${this.icon('auto')}</span><span class="re8ch-nav__sr">${escapeHtml(ui.autoTheme)}</span></button>
        <button class="re8ch-nav__theme-zone re8ch-nav__theme-zone--light" type="button" data-theme-option="light" aria-label="${escapeHtml(ui.lightTheme)}" title="${escapeHtml(ui.lightTheme)}"><span class="re8ch-nav__theme-icon" aria-hidden="true">${this.icon('sun')}</span><span class="re8ch-nav__sr">${escapeHtml(ui.lightTheme)}</span></button>
      </div>`;
  }

  renderAccessibilityMenu(ui) {
    return `
      <div class="re8ch-nav__menu-wrap">
        <button class="re8ch-nav__icon-button" type="button" data-re8ch-menu-button="accessibility" aria-expanded="false" aria-label="${escapeHtml(ui.accessibility)}" title="${escapeHtml(ui.accessibility)}">
          ${this.icon('accessibility')}
        </button>
        <div class="re8ch-nav__popover re8ch-nav__accessibility-menu" data-re8ch-menu="accessibility">
          <div class="re8ch-nav__a11y-toggles" role="group" aria-label="${escapeHtml(ui.accessibilitySettings)}">
            <label title="${escapeHtml(ui.reduceMotion)}"><input type="checkbox" data-accessibility-option="reduceMotion"><span aria-hidden="true">${this.icon('motion')}</span><span class="re8ch-nav__sr">${escapeHtml(ui.reduceMotion)}</span></label>
            <label title="${escapeHtml(ui.highContrast)}"><input type="checkbox" data-accessibility-option="highContrast"><span aria-hidden="true">${this.icon('contrast')}</span><span class="re8ch-nav__sr">${escapeHtml(ui.highContrast)}</span></label>
            <label title="${escapeHtml(ui.largerText)}"><input type="checkbox" data-accessibility-option="largerText"><span aria-hidden="true">Aa</span><span class="re8ch-nav__sr">${escapeHtml(ui.largerText)}</span></label>
          </div>
          <div class="re8ch-nav__dial-label">
            <span><strong>${escapeHtml(ui.glass)}</strong><output data-glass-output>78%</output></span>
            <input class="re8ch-nav__opacity-slider" type="range" min="10" max="90" step="1" value="78"
              data-accessibility-range="glassOpacity" aria-label="${escapeHtml(ui.glassOpacity)}">

          </div>
        </div>
      </div>`;
  }

  icon(name) {
    const icons = {
      "languages": "<svg aria-hidden=\"true\" xmlns=\"http://www.w3.org/2000/svg\" width=\"24\" height=\"24\" viewBox=\"0 0 24 24\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"2\" stroke-linecap=\"round\" stroke-linejoin=\"round\" > <path d=\"m5 8 6 6\" /> <path d=\"m4 14 6-6 2-3\" /> <path d=\"M2 5h12\" /> <path d=\"M7 2h1\" /> <path d=\"m22 22-5-10-5 10\" /> <path d=\"M14 18h6\" /> </svg> ",
      "chevron": "<svg aria-hidden=\"true\" xmlns=\"http://www.w3.org/2000/svg\" width=\"24\" height=\"24\" viewBox=\"0 0 24 24\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"2\" stroke-linecap=\"round\" stroke-linejoin=\"round\" > <path d=\"m6 9 6 6 6-6\" /> </svg> ",
      "accessibility": "<svg aria-hidden=\"true\" xmlns=\"http://www.w3.org/2000/svg\" width=\"24\" height=\"24\" viewBox=\"0 0 24 24\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"2\" stroke-linecap=\"round\" stroke-linejoin=\"round\" > <circle cx=\"16\" cy=\"4\" r=\"1\" /> <path d=\"m18 19 1-7-6 1\" /> <path d=\"m5 8 3-3 5.5 3-2.36 3.5\" /> <path d=\"M4.24 14.5a5 5 0 0 0 6.88 6\" /> <path d=\"M13.76 17.5a5 5 0 0 0-6.88-6\" /> </svg> ",
      "motion": "<svg aria-hidden=\"true\" xmlns=\"http://www.w3.org/2000/svg\" width=\"24\" height=\"24\" viewBox=\"0 0 24 24\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"2\" stroke-linecap=\"round\" stroke-linejoin=\"round\" > <rect x=\"14\" y=\"3\" width=\"5\" height=\"18\" rx=\"1\" /> <rect x=\"5\" y=\"3\" width=\"5\" height=\"18\" rx=\"1\" /> </svg> ",
      "contrast": "<svg aria-hidden=\"true\" xmlns=\"http://www.w3.org/2000/svg\" width=\"24\" height=\"24\" viewBox=\"0 0 24 24\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"2\" stroke-linecap=\"round\" stroke-linejoin=\"round\" > <circle cx=\"12\" cy=\"12\" r=\"10\" /> <path d=\"M12 18a6 6 0 0 0 0-12v12z\" /> </svg> ",
      "moon": "<svg aria-hidden=\"true\" xmlns=\"http://www.w3.org/2000/svg\" width=\"24\" height=\"24\" viewBox=\"0 0 24 24\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"2\" stroke-linecap=\"round\" stroke-linejoin=\"round\" > <path d=\"M20.985 12.486a9 9 0 1 1-9.473-9.472c.405-.022.617.46.402.803a6 6 0 0 0 8.268 8.268c.344-.215.825-.004.803.401\" /> </svg> ",
      "auto": "<svg aria-hidden=\"true\" xmlns=\"http://www.w3.org/2000/svg\" width=\"24\" height=\"24\" viewBox=\"0 0 24 24\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"2\" stroke-linecap=\"round\" stroke-linejoin=\"round\" > <circle cx=\"12\" cy=\"12\" r=\"10\" /> <path d=\"M12 6v6h4\" /> </svg> ",
      "sun": "<svg aria-hidden=\"true\" xmlns=\"http://www.w3.org/2000/svg\" width=\"24\" height=\"24\" viewBox=\"0 0 24 24\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"2\" stroke-linecap=\"round\" stroke-linejoin=\"round\" > <circle cx=\"12\" cy=\"12\" r=\"4\" /> <path d=\"M12 2v2\" /> <path d=\"M12 20v2\" /> <path d=\"m4.93 4.93 1.41 1.41\" /> <path d=\"m17.66 17.66 1.41 1.41\" /> <path d=\"M2 12h2\" /> <path d=\"M20 12h2\" /> <path d=\"m6.34 17.66-1.41 1.41\" /> <path d=\"m19.07 4.93-1.41 1.41\" /> </svg> "
};
    return icons[name] || icons.sun;
  }

  bindEvents() {
    this.shadowRoot.querySelectorAll('[data-workspace]').forEach(select => {
      select.addEventListener('change', () => {
        const ref = select.value;
        select.value = this.workspace.selected;
        if (this.workspace.organizations.some(row => row.ref === ref && row.available)) {
          this.dispatchEvent(new CustomEvent('re8ch-workspace-change', { detail: { ref }, bubbles: true, composed: true }));
        }
      }, { signal: this.abortController.signal });
    });
    const { signal } = this.abortController;
    // own:popup
    this.shadowRoot.querySelectorAll('a[target="re8ch-user-hub"]').forEach((link) => {
      link.addEventListener('click', (event) => {
        if (event.button !== 0 || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return;
        const width = 480;
        const height = 720;
        const left = Math.round(window.screenX + Math.max(0, (window.outerWidth - width) / 2));
        const top = Math.round(window.screenY + Math.max(0, (window.outerHeight - height) / 2));
        const popup = window.open(link.href, link.target, `popup,width=${width},height=${height},left=${left},top=${top}`);
        if (!popup) return;
        event.preventDefault();
        popup.focus();
      }, { signal });
    });
    // own:end
    const strip = this.shadowRoot.querySelector('.re8ch-nav__inner');
    // Sample the surfaces under the lettering, independently of the page theme.
    // A single page can scroll from a dark photograph to a white section.
    if (strip && document.elementsFromPoint) {
      const zones = [...strip.children].filter(el => el.matches('a,button,div'));
      const mark = this.data.productId === '8iops' && strip.querySelector('.re8ch-nav__mark img');
      const original = mark && mark.src;
      let frame = 0;
      const sample = () => {
        frame = 0;
        const ink = zones.map(zone => {
          const box = zone.getBoundingClientRect();
          if (!box.width) return false;
          const stack = document.elementsFromPoint(box.left + box.width / 2, box.top + 14);
          for (const el of stack) {
            if (el === this || this.contains(el)) continue;
            const rgb = getComputedStyle(el).backgroundColor.match(/[\d.]+/g);
            if (!rgb || Number(rgb[3] ?? 1) < .55) continue;
            return .213 * rgb[0] + .715 * rgb[1] + .072 * rgb[2] < 130;
          }
          return false;
        });
        zones.forEach((zone, index) => zone.toggleAttribute('data-light-ink', ink[index]));
        if (mark) {
          const src = ink[0] ? original.replace('/icon.svg', '/icon-dark.svg') : original;
          if (mark.src !== src) mark.src = src;
        }
      };
      const schedule = () => { if (!frame) frame = requestAnimationFrame(sample); };
      for (const name of ['scroll', 'resize', 'load', 're8ch-theme-change']) {
        window.addEventListener(name, schedule, { passive: true, signal });
      }
      signal.addEventListener('abort', () => cancelAnimationFrame(frame), { once: true });
      schedule();
    }
    if (strip && window.matchMedia?.('(hover:hover) and (prefers-reduced-motion:no-preference)').matches) {
      strip.addEventListener('pointermove', event => {
        strip.style.setProperty('--shine-x', (event.clientX - strip.getBoundingClientRect().left) + 'px');
      }, { signal, passive:true });
      strip.addEventListener('pointerleave', () => strip.style.removeProperty('--shine-x'), { signal });
    }
    const menuButton = this.shadowRoot.querySelector('.re8ch-nav__menu');
    const panel = this.shadowRoot.querySelector('.re8ch-nav__panel');
    menuButton?.addEventListener('click', () => {
      const open = this.classList.toggle('is-open');
      menuButton.setAttribute('aria-expanded', open ? 'true' : 'false');
      panel.toggleAttribute('data-open', open);
    }, { signal });

    this.shadowRoot.querySelectorAll('[data-language-option]').forEach((button) => {
      button.addEventListener('click', () => {
        if (button.getAttribute('aria-disabled') === 'true') return;
        const href = button.dataset.href;
        try {
          localStorage.setItem(STORAGE_KEYS.localeChoice, button.dataset.languageOption || '');
          localStorage.setItem(STORAGE_KEYS.localeManual, '1');
          document.cookie = `${STORAGE_KEYS.localeChoice}=${encodeURIComponent(button.dataset.languageOption || '')}; Max-Age=31536000; Path=/; SameSite=Lax; Secure`;
        } catch {}
        this.setAttribute('locale', button.dataset.languageOption);
        document.documentElement.lang = button.dataset.languageOption;
        document.documentElement.dataset.locale = button.dataset.languageOption;
        document.querySelectorAll('re8ch-footer').forEach((footer) => footer.setAttribute('locale', button.dataset.languageOption));
        if (href) window.location.href = href;
        this.dispatchEvent(new CustomEvent('re8ch-language-change', { bubbles: true, detail: { locale: button.dataset.languageOption } }));
      }, { signal });
    });

    this.shadowRoot.querySelectorAll('[data-re8ch-menu-button]').forEach((button) => {
      button.addEventListener('click', () => {
        const name = button.dataset.re8chMenuButton;
        const menu = this.shadowRoot.querySelector(`[data-re8ch-menu="${name}"]`);
        const open = !menu.hasAttribute('data-open');
        this.closePopovers();
        menu.toggleAttribute('data-open', open);
        button.setAttribute('aria-expanded', open ? 'true' : 'false');
      }, { signal });
    });

    this.shadowRoot.querySelectorAll('[data-theme-option]').forEach((button) => {
      button.addEventListener('click', () => {
        this.applyTheme(button.dataset.themeOption, true);
        this.closePopovers();
      }, { signal });
    });

    this.shadowRoot.querySelectorAll('[data-accessibility-option]').forEach((input) => {
      input.addEventListener('change', () => {
        this.accessibility[input.dataset.accessibilityOption] = input.checked;
        writeAccessibility(this.accessibility);
        this.applyAccessibility();
      }, { signal });
    });

    this.shadowRoot.querySelectorAll('[data-accessibility-range]').forEach((input) => {
      input.addEventListener('input', () => this.setGlassOpacity(Number(input.value) / 100), { signal });
    });

    this.shadowRoot.addEventListener('keydown', (event) => {
      if (event.key === 'Escape') {
        this.closePopovers();
        this.classList.remove('is-open');
        menuButton?.setAttribute('aria-expanded', 'false');
      }
    }, { signal });
  }

  closePopovers() {
    this.shadowRoot.querySelectorAll('[data-re8ch-menu]').forEach((menu) => menu.removeAttribute('data-open'));
    this.shadowRoot.querySelectorAll('[data-re8ch-menu-button]').forEach((button) => button.setAttribute('aria-expanded', 'false'));
  }

  applyTheme(preference, persist = false) {
    this.themePreference = resolveThemePreference(preference);
    const resolved = resolveTheme(this.themePreference);
    if (persist) localStorage.setItem(STORAGE_KEYS.theme, this.themePreference);
    // Keep the declarative attribute in sync so a later rerender/reconnect does
    // not restore the original theme supplied by the embedding page.
    if (this.getAttribute('theme') !== this.themePreference) this.setAttribute('theme', this.themePreference);
    document.documentElement.dataset.theme = resolved;
    document.documentElement.dataset.themePreference = this.themePreference;
    this.setAttribute('data-theme', resolved);
    this.syncControlState();
    this.syncFooters(resolved);
    window.dispatchEvent(new CustomEvent('re8ch-theme-change', { detail: { theme: resolved, preference: this.themePreference } }));
  }

  syncFooters(theme = this.getAttribute('data-theme')) {
    const data = this.data || this.parseData();
    document.querySelectorAll('re8ch-footer').forEach((footer) => {
      footer.setAttribute('locale', data.locale);
      footer.setAttribute('language-options', JSON.stringify(data.languages || []));
      footer.setAttribute('language-mode', data.languageMode || 'global');
      if (theme) footer.setAttribute('theme', theme);
    });
  }

  applyAccessibility() {
    const opacity = this.accessibility.highContrast ? GLASS_OPACITY_MAX : (this.accessibility.glassOpacity || DEFAULT_GLASS_OPACITY);
    document.documentElement.dataset.re8chReduceMotion = this.accessibility.reduceMotion ? 'true' : 'false';
    document.documentElement.dataset.re8chHighContrast = this.accessibility.highContrast ? 'true' : 'false';
    document.documentElement.dataset.re8chLargerText = this.accessibility.largerText ? 'true' : 'false';
    document.documentElement.dataset.re8chGlassOpacity = String(opacity);
    document.documentElement.style.setProperty('--re8ch-nav-glass-opacity', String(opacity));
    this.style.setProperty('--re8ch-nav-glass-opacity', String(opacity));
    this.syncControlState();
    window.dispatchEvent(new CustomEvent('re8ch-accessibility-change', { detail: { ...this.accessibility, glassOpacity: opacity } }));
  }


  setGlassOpacity(value) {
    this.accessibility.glassOpacity = clampGlassOpacity(value);
    writeAccessibility(this.accessibility);
    this.applyAccessibility();
  }

  syncControlState() {
    if (!this.shadowRoot) return;
    this.shadowRoot.querySelectorAll('[data-theme-option]').forEach((button) => {
      button.setAttribute('aria-current', String(button.dataset.themeOption === this.themePreference));
      button.setAttribute('aria-pressed', String(button.dataset.themeOption === this.themePreference));
    });
    this.shadowRoot.querySelectorAll('[data-accessibility-option]').forEach((input) => {
      input.checked = Boolean(this.accessibility?.[input.dataset.accessibilityOption]);
    });
    this.shadowRoot.querySelectorAll('[data-accessibility-range]').forEach((input) => {
      const value = this.accessibility.highContrast ? GLASS_OPACITY_MAX : this.accessibility.glassOpacity;
      input.value = String(Math.round(value * 100));
      input.disabled = this.accessibility.highContrast;
      input.setAttribute('aria-valuetext', `${input.value}%`);
    });
    this.shadowRoot.querySelectorAll('[data-glass-output]').forEach((output) => {
      output.textContent = `${Math.round((this.accessibility.highContrast ? GLASS_OPACITY_MAX : (this.accessibility?.glassOpacity || DEFAULT_GLASS_OPACITY)) * 100)}%`;
    });
  }
}

if (!customElements.get('re8ch-navigator')) {
  customElements.define('re8ch-navigator', Re8chNavigator);
}

window.Re8chNavigator = Re8chNavigator;
})();

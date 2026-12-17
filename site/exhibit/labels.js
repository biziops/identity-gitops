export const strings = Object.fromEntries(
  `en|Explore|Activity|Discussions|Issues|Projects|Refresh|No public entries|Unavailable|Reset|Releases
zh-CN|查看详情|开发动态|讨论|待解决|项目|刷新|暂无公开条目|暂时无法获取|复位|版本
zh-TW|查看詳情|開發動態|討論|待解決|專案|重新整理|沒有公開項目|暫時無法取得|重設|版本
es|Explorar|Actividad|Debates|Incidencias|Proyectos|Actualizar|Sin datos públicos|No disponible|Restablecer|Versiones
ar|استكشف|النشاط|المناقشات|المشكلات|المشاريع|تحديث|لا عناصر عامة|غير متاح|إعادة ضبط|الإصدارات
hi|देखें|गतिविधि|चर्चाएँ|समस्याएँ|परियोजनाएँ|रीफ़्रेश|कोई सार्वजनिक प्रविष्टि नहीं|अनुपलब्ध|रीसेट|रिलीज़
pt-BR|Explorar|Atividade|Discussões|Problemas|Projetos|Atualizar|Sem itens públicos|Indisponível|Redefinir|Versões
bn|দেখুন|কার্যকলাপ|আলোচনা|সমস্যা|প্রকল্প|রিফ্রেশ|কোনো প্রকাশ্য তথ্য নেই|অনুপলব্ধ|রিসেট|রিলিজ
ru|Подробнее|Активность|Обсуждения|Задачи|Проекты|Обновить|Нет открытых записей|Недоступно|Сброс|Версии
ja|詳細を見る|アクティビティ|議論|課題|プロジェクト|更新|公開項目なし|取得できません|リセット|リリース
fr|Explorer|Activité|Discussions|Tickets|Projets|Actualiser|Aucun élément public|Indisponible|Réinitialiser|Versions
de|Entdecken|Aktivität|Diskussionen|Aufgaben|Projekte|Aktualisieren|Keine öffentlichen Einträge|Nicht verfügbar|Zurücksetzen|Versionen
ko|자세히 보기|활동|토론|이슈|프로젝트|새로 고침|공개 항목 없음|사용 불가|초기화|릴리스
id|Jelajahi|Aktivitas|Diskusi|Masalah|Proyek|Muat ulang|Tidak ada entri publik|Tidak tersedia|Atur ulang|Rilis
tr|Keşfet|Etkinlik|Tartışmalar|Sorunlar|Projeler|Yenile|Herkese açık kayıt yok|Kullanılamıyor|Sıfırla|Sürümler
vi|Khám phá|Hoạt động|Thảo luận|Vấn đề|Dự án|Làm mới|Không có mục công khai|Không khả dụng|Đặt lại|Bản phát hành
it|Esplora|Attività|Discussioni|Problemi|Progetti|Aggiorna|Nessuna voce pubblica|Non disponibile|Ripristina|Versioni
fa|کاوش|فعالیت|گفتگوها|مسائل|پروژه‌ها|تازه‌سازی|مورد عمومی نیست|در دسترس نیست|بازنشانی|انتشارها
ur|دیکھیں|سرگرمی|گفتگو|مسائل|منصوبے|تازہ کریں|کوئی عوامی اندراج نہیں|دستیاب نہیں|دوبارہ ترتیب دیں|ریلیز
th|สำรวจ|กิจกรรม|การสนทนา|ปัญหา|โครงการ|รีเฟรช|ไม่มีรายการสาธารณะ|ไม่พร้อมใช้งาน|รีเซ็ต|รุ่น
pl|Odkryj|Aktywność|Dyskusje|Zgłoszenia|Projekty|Odśwież|Brak publicznych wpisów|Niedostępne|Resetuj|Wydania
fil|Tuklasin|Aktibidad|Talakayan|Isyu|Proyekto|I-refresh|Walang pampublikong tala|Hindi available|I-reset|Mga bersyon
he|פרטים|פעילות|דיונים|בעיות|פרויקטים|רענון|אין פריטים ציבוריים|לא זמין|איפוס|גרסאות
ms|Teroka|Aktiviti|Perbincangan|Isu|Projek|Muat semula|Tiada entri awam|Tidak tersedia|Tetap semula|Keluaran
nl|Ontdek|Activiteit|Discussies|Meldingen|Projecten|Vernieuwen|Geen openbare items|Niet beschikbaar|Herstellen|Versies
sw|Chunguza|Shughuli|Majadiliano|Masuala|Miradi|Onyesha upya|Hakuna taarifa za umma|Haipatikani|Weka upya|Matoleo
uk|Докладніше|Активність|Обговорення|Завдання|Проєкти|Оновити|Немає публічних записів|Недоступно|Скинути|Релізи`
    .split("\n")
    .map((line) => {
      const [id, ...words] = line.split("|");
      return [id, words];
    }),
);

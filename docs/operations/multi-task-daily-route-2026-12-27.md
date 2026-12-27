## מטרה
להפעיל כמה משימות ומשלוחים של אותו נהג/רכב במסגרת קו יומי אחד, נסיעת GPS אחת וסיום מבוקר אחד — תוך שמירת תיעוד נפרד לכל לקוח.

## מה מומש בענף
- קשר מפורש ומוגבל לצי בין קו יומי למשימות, עם הרשאות תפקיד, RLS, נעילות ובדיקות שיוך נהג/רכב/משלוחים.
- התאמת שערי הפעלת הקו ופתיחת הנסיעה כך שרק משימות המשויכות במפורש לקו מותרות.
- השלמה אטומית שבודקת את כל המשימות, המשלוחים, תחנות המסירה, הוכחות המסירה ותעודות המשלוח לפני סגירת הנסיעה והקו.
- ממשק מנהל לצירוף משימה לקו רק לאחר שתחנות המשלוח שלה שויכו לתחנות פיזיות.
- במסך נסיעות פעילות מוצגות המשימות בקו, סטטוס כל משימה וקישורים ישירים לרשומות המשלוח הנפרדות של הלקוחות.
- במסך הנהג מוצג סדר התחנות הפיזיות בקו, התחנה הממתינה הראשונה מודגשת כ״התחנה הבאה״, ולכל תחנה מוצג סטטוס, כמות שנמדדה או סיבת דילוג.
- פרטי משלוחים ותחנות נטענים רק עבור קווים פעילים ובהיקף הצי של המשתמש.
- נוספו בדיקות חוזיות למסלול, ניווט לרשומת משלוח, שליפת תחנות וסדר התחנות.
- נשמר איסור על הסקת משקל ממספר משטחים/קרטונים/יחידות.

## מה עדיין חסר לפני Preview acceptance
- ה־UI של סדר התחנות הוא כרגע תצוגה בלבד; פעולת השלמת התחנה ממשיכה דרך מסך העבודה/יומן השקילה הקיים.
- אין יצירה או קיבוץ אוטומטי של תחנות פיזיות מתוך כתובות המשימות.
- אין עדיין עריכה/הסרה בטוחה של משימות ותחנות לפני dispatch.
- מיגרציית SQL לא הורצה ב-Supabase; נדרשים יישור היסטוריית Test, הרצה בסביבה מבודדת, בדיקות RLS/tenant isolation/concurrency/idempotency ובדיקות מסלול יחיד.
- נדרשת בדיקת iPhone ב-Preview עם נהג ומנהל אמיתיים (לא נתוני Production).

## בדיקות וגבולות
- CI על SHA `6ca53d5f01fe52783f8aebfb721c06e0d5e61c8a` עבר את כל הבדיקות, audit התלויות ובניית Next.js (run [52100531489](https://github.com/vb6kdhjpjf-hub/Trucksafe-fleet-/actions/runs/52100531489)).
- שינוי סדר התחנות נמצא ב-SHA `190e7e12818d046da8d9334be736041b6ff08ca2`; CI run [52101336994](https://github.com/vb6kdhjpjf-hub/Trucksafe-fleet-/actions/runs/52101336994) עדיין ממתין.
- PR נשאר Draft ואינו מוכן למיזוג.
- לא הופעלה מיגרציה ב-Test או ב-Production; לא בוצע merge ל-main ולא בוצעה פריסת Production.


- Follow-up navigation change: the active route's highlighted next stop links directly to its existing load-ledger card (`/daily-work#daily-stop-<id>`). Each daily stop now exposes a stable anchor; this reuses the existing server-validated measurement workflow rather than adding a duplicate stop-completion mechanism. CI for the navigation change is pending.


## Test database observation (read-only, 2026-12-27)
- The existing Test project still has no `public.daily_work_plan_tasks` relation.
- Its `public.finish_trip` and `public.start_daily_work_plan_trip` definitions are the pre-PR75 versions; the daily-plan activation trigger is present and still points to `private.reject_daily_plan_if_other_work_active()`.
- The PR75 migration has not been applied. Because the Test project's migration history differs from the repository history, do not attempt a blind migration-history repair or apply this migration to the shared Test database. Validate in a separate isolated PostgreSQL/Supabase branch before any Preview deployment.

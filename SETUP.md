# Powtórki — uruchomienie (ok. 5 minut, robisz to raz)

## 1. Baza danych (Supabase)
1. Otwórz https://github.com/C3bvl4q/potworki/blob/main/db/setup.sql i kliknij ikonę **Copy raw file** (dwa kwadraciki w prawym górnym rogu podglądu pliku).
2. W Supabase, w swoim projekcie: lewe menu → **SQL Editor** → **New query**.
3. Wklej całość (Ctrl+V) i kliknij **Run** (lub Ctrl+Enter).
   - Powinno pokazać „Success. No rows returned”.
   - Jeśli wyskoczy okienko o „destructive operations” (skrypt czyści katalog poziomów, żeby go wpisać od nowa), kliknij **Run this query**.

Skrypt można uruchamiać wielokrotnie: przy każdej aktualizacji gry wkleisz go jeszcze raz.

## 2. Logowanie bez maili
Supabase → **Authentication** → **Sign In / Providers** (lub Providers) → **Email**:
- **Confirm email**: WYŁĄCZ (gracze logują się nickiem, nie mają skrzynki).
- „Allow new users to sign up” / „Enable Email provider”: WŁĄCZONE.
- Kliknij **Save**.

## 3. Strona (GitHub Pages)
GitHub → repo **potworki** → **Settings** → **Pages** →
- Source: **Deploy from a branch**
- Branch: **main**, folder **/ (root)** → **Save**.

Po 1–2 minutach gra jest pod adresem: **https://c3bvl4q.github.io/potworki/**

## 4. Zostań adminem (panel graczy: reset hasła i postępu)
1. Na stronie gry załóż konto (np. nick `C3bvl4q`).
2. W Supabase → **SQL Editor** → New query → wklej (wpisz swój nick zamiast TwojNick) → Run:
```sql
update public.profiles set is_admin = true where lower(login) = lower('TwojNick');
```
3. Odśwież grę. W **Profilu** pojawi się „Panel admina”.

## Jak to działa (w skrócie)
- **Konto** = nick + hasło. Postęp zapisuje się na serwerze, więc działa na komputerze i tablecie.
- **Złoto, gwiazdki, skrzynie, zakupy i osiągnięcia liczy serwer.** Gra wysyła tylko wynik bitwy, a serwer go sprawdza (czas, liczba pytań, celność). Nie da się dopisać sobie złota.
- **Piaskownica (dev):** każdy gracz ma osobny, czysty zapis do eksperymentów (narzędzia dev, bitwy bez pytań). Nigdy nie liczy się do rankingu.
- **Gość:** można grać bez konta; postęp tylko w tej przeglądarce.
- **Bez internetu:** wynik bitwy czeka w kolejce i wysyła się sam po powrocie sieci (do 3 h).
- **Zdjęcie profilowe** trafia do Supabase Storage (bucket `avatars`, tworzony przez skrypt).

## Gdy gra cała klasa naraz
Supabase → **Authentication** → **Rate Limits**: podnieś limit rejestracji/logowań z jednego IP (np. 100 na 5 min), bo w szkole wszyscy mają jedno IP.

## Kiedy coś nie działa
- „Serwer wymaga potwierdzania maili” przy rejestracji → krok 2.
- „Błąd serwera: function … does not exist” → skrypt z kroku 1 nie został uruchomiony (albo nie w całości).
- Darmowy Supabase usypia projekt po 7 dniach bez ruchu. Wejdź wtedy na supabase.com i kliknij **Restore project**.

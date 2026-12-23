#!/usr/bin/env bash
# napraw_mp4.sh — przywraca pliki MP4 uszkodzone przez uszkodz_mp4.sh
#
# Robi dwie rzeczy:
#   1. zawartość: odczytuje trailer z końca pliku ([nagłówek][rozmiar][znacznik]),
#      odtwarza nagłówek i ucinа plik do oryginalnego rozmiaru → plik jest
#      identyczny (bajt w bajt) ze stanem sprzed uszkodzenia;
#   2. nazwy: znajduje plik(i) mapy w katalogu skryptu — to pliki fileN
#      (bez rozszerzenia), których zawartość po dekodowaniu z base64 zaczyna
#      się od znacznika #MP4MAP1 — dekoduje je, przywraca oryginalne nazwy,
#      po czym kasuje zużyte wpisy/plik mapy.
#
# Wspiera też stary format: names.txt (zwykły tekst, bez base64).
#
# Użycie:
#   ./napraw_mp4.sh                 # tryb auto: wszystkie *.mp4 w katalogu skryptu
#                                   # i podkatalogach + wszystkie wpisy z mapy
#   ./napraw_mp4.sh film1.mp4 ...   # tylko podane pliki (i ich wpisy z mapy)
#
# UWAGA: jeśli uszkadzałeś z HEADER_LEN=64, naprawiaj też z HEADER_LEN=64.

set -euo pipefail

MAGIC="MP4REV1!"       # musi być zgodne z uszkodz_mp4.sh
SIZE_LEN=20
HEADER_LEN="${HEADER_LEN:-32}"   # musi być zgodne z uszkodz_mp4.sh
MAP_MARKER="#MP4MAP1"  # pierwsza linia mapy (wersja plain, przed base64)

usage() {
    echo "Użycie: $0 [plik.mp4 ...]" >&2
    echo "  bez argumentów : naprawia wszystkie *.mp4 w katalogu skryptu i podkatalogach" >&2
    echo "                  oraz przywraca nazwy z pliku mapy (fileN, base64)" >&2
    echo "  z argumentami  : naprawia tylko podane pliki (i ich wpisy z mapy)" >&2
    exit 1
}

case "${1:-}" in -h|--help) usage ;; esac

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
names_file="$script_dir/names.txt"      # stary format (kompatybilność wstecz)
MAP_STAGING="$script_dir/.maptmp"       # skrytka na wpisy w trakcie pracy

# ścieżka bezwzględna (z normalizacją "." i "..")
abs() {
    if command -v realpath >/dev/null 2>&1; then
        realpath -m -- "$1"
    else
        case "$1" in /*) printf '%s\n' "$1" ;; *) printf '%s/%s\n' "$PWD" "$1" ;; esac
    fi
}

# Czy plik to mapa w formacie base64? (dekoduje się i zaczyna od znacznika)
is_b64_map() {
    local d first
    [ -f "$1" ] || return 1
    d=$(base64 -d -- "$1" 2>/dev/null) || return 1
    first=${d%%$'\n'*}
    [ "$first" = "$MAP_MARKER" ]
}

# --- odkryj pliki mapy w katalogu skryptu (kolejność: stary names.txt,
#     fileN rosnąco, na końcu .maptmp) ---
map_files=()
if [ -f "$names_file" ]; then
    map_files+=("$names_file")
fi
fileN_buf=()
for p in "$script_dir"/file*; do
    [ -f "$p" ] || continue
    b="${p##*/}"
    [[ "$b" =~ ^file[0-9]+$ ]] || continue
    if is_b64_map "$p"; then fileN_buf+=("$p"); fi
done
if [ "${#fileN_buf[@]}" -gt 0 ]; then
    while IFS= read -r p; do map_files+=("$p"); done < <(
        for p in "${fileN_buf[@]}"; do
            b="${p##*/}"
            printf '%s\t%s\n' "${b#file}" "$p"
        done | sort -n | cut -f2 -
    )
fi
if [ -f "$MAP_STAGING" ]; then
    map_files+=("$MAP_STAGING")
fi

# --- wczytaj wpisy wszystkich map (kolejność zachowana) ---
ent_rel=(); ent_orig=()
for mf in "${map_files[@]}"; do
    [ -f "$mf" ] || continue
    while IFS=$'\t' read -r np op; do
        [ -z "$np" ] && continue
        [ "$np" = "$MAP_MARKER" ] && continue
        ent_rel+=("$np"); ent_orig+=("${op:-}")
    done < <(
        case "$mf" in
            "$names_file"|"${MAP_STAGING}") cat -- "$mf" ;;
            *) base64 -d -- "$mf" 2>/dev/null || true ;;
        esac
    )
done

# --- zestaw plików do przetworzenia ---
auto=0
if [ $# -ge 1 ]; then
    files=()
    for a in "$@"; do files+=("$(abs "$a")"); done
else
    auto=1
    files=()
    while IFS= read -r -d '' f; do
        files+=("$f")
    done < <(find "$script_dir" -type f -iname '*.mp4' -print0)
    # dorzuć pliki wskazane w mapie (fileN bez rozszerzenia — find ich nie widzi)
    if [ "${#ent_rel[@]}" -gt 0 ]; then
        for i in "${!ent_rel[@]}"; do
            case "${ent_rel[i]}" in
                /*) t="${ent_rel[i]}" ;;
                *)  t="$script_dir/${ent_rel[i]}" ;;
            esac
            if [ -f "$t" ]; then files+=("$t"); fi
        done
    fi
    if [ "${#files[@]}" -eq 0 ]; then
        echo "Nie znaleziono plików .mp4 ani wpisów w mapie w: $script_dir"
        exit 0
    fi
    echo "Tryb automatyczny: do przetworzenia ${#files[@]} plików w: $script_dir"
fi

magic_len=${#MAGIC}
trailer_len=$((HEADER_LEN + SIZE_LEN + magic_len))

# Pliki tymczasowe: znacznik porównujemy przez cmp (bez $(...) na binarnych
# danych — bash wycina wtedy bajty 0x00 i wypisuje ostrzeżenie).
tmp=""
magic_file=""
trap '[ -n "$tmp" ] && rm -f "$tmp"; [ -n "$magic_file" ] && rm -f "$magic_file"' EXIT
tmp=$(mktemp)
magic_file=$(mktemp)
printf '%s' "$MAGIC" > "$magic_file"

n_ok=0; n_skip=0; n_err=0

# ===================== 1. naprawa zawartości =====================
for f in "${files[@]}"; do
    if [ ! -f "$f" ]; then
        echo "POMINIĘTY (nie istnieje): $f" >&2
        n_err=$((n_err+1)); continue
    fi

    size=$(( $(wc -c < "$f") ))

    if [ "$size" -lt "$trailer_len" ]; then
        echo "POMINIĘTY (za mały, brak trailera): $f" >&2
        n_err=$((n_err+1)); continue
    fi

    # 1) Sprawdź znacznik na końcu pliku
    if ! tail -c "$magic_len" "$f" > "$tmp" 2>/dev/null; then
        echo "POMINIĘTY (brak prawa odczytu): $f" >&2
        n_err=$((n_err+1)); continue
    fi
    if ! cmp -s "$tmp" "$magic_file"; then
        # w trybie auto pomijamy po cichu (zwykły, nienaruszony plik)
        if [ "$auto" -eq 0 ]; then
            echo "POMINIĘTY (brak znacznika — plik nie jest uszkodzony przez uszkodz_mp4.sh): $f" >&2
        fi
        n_skip=$((n_skip+1)); continue
    fi

    # 2) Odczytaj zapisany rozmiar oryginalny (20 cyfr ASCII przed znacznikiem)
    orig_size_str=$(dd if="$f" bs=1 skip=$((size - magic_len - SIZE_LEN)) \
                       count="$SIZE_LEN" status=none)
    # 10# wymusza system dziesiętny (inaczej zera wiodące = ósemkowy)
    orig_size=$(( 10#$orig_size_str ))

    expected=$((size - trailer_len))
    if [ "$orig_size" -ne "$expected" ] || [ "$orig_size" -lt "$HEADER_LEN" ]; then
        echo "BŁĄD: niespójny trailer w $f (zapisano $orig_size, oczekiwano $expected). Pomijam." >&2
        n_err=$((n_err+1)); continue
    fi

    # 3) Wyciągnij oryginalny nagłówek z trailera
    if ! dd if="$f" of="$tmp" bs=1 skip="$expected" count="$HEADER_LEN" status=none; then
        echo "BŁĄD: nie udało się odczytać nagłówka z $f. Pomijam." >&2
        n_err=$((n_err+1)); continue
    fi

    # 4) Ucin plik do oryginalnego rozmiaru (usuwamy trailer)
    truncate -s "$orig_size" "$f"

    # 5) Wpisz oryginalny nagłówek z powrotem na początek
    dd if="$tmp" of="$f" bs=1 conv=notrunc status=none

    final=$(( $(wc -c < "$f") ))
    echo "NAPRAWIONO: $f  (rozmiar $final)"
    n_ok=$((n_ok+1))
done

# ===================== 2. przywrócenie nazw z mapy =====================
n_name=0
if [ "${#ent_rel[@]}" -gt 0 ]; then
    kept_rel=(); kept_orig=()

    # od końca: przy łańcuchach zmian (fileA→fileB→fileC) odwracana kolejność
    # daje poprawny wynik
    for ((i=${#ent_rel[@]}-1; i>=0; i--)); do
        np="${ent_rel[i]}"; op="${ent_orig[i]}"
        case "$np" in
            /*) full="$np" ;;
            *)  full="$script_dir/$np" ;;
        esac

        # zakres: tryb auto → wszystkie wpisy; z argumentami → tylko wskazane pliki
        if [ "$auto" -eq 0 ]; then
            allowed=0
            full_a="$(abs "$full")"
            for a in "${files[@]}"; do
                if [ "$a" = "$full_a" ]; then allowed=1; break; fi
            done
            if [ "$allowed" -eq 0 ]; then
                kept_rel+=("$np"); kept_orig+=("$op")   # zostawiamy na później
                continue
            fi
        fi

        if [ ! -e "$full" ]; then
            # pliku już nie ma (nazwa przywrócona wcześniej albo plik skasowany)
            if [ "$auto" -eq 0 ]; then
                echo "WPIS POMINIĘTY (plik nie istnieje): $np" >&2
            fi
            continue                                        # kasujemy wpis
        fi

        dir="${full%/*}"
        dest="$dir/$op"
        if [ "$dest" != "$full" ] && [ -e "$dest" ]; then
            echo "BŁĄD: nie zmieniam nazwy — $dest już istnieje (zostawiam wpis: $np → $op)" >&2
            kept_rel+=("$np"); kept_orig+=("$op")
            continue
        fi
        if [ "$dest" != "$full" ]; then
            if ! mv -- "$full" "$dest"; then
                echo "BŁĄD: nie udało się przywrócić nazwy: $np" >&2
                kept_rel+=("$np"); kept_orig+=("$op")
                continue
            fi
            echo "PRZYWRONO NAZWĘ: $full → $dest"
            n_name=$((n_name+1))
        fi
        # wpis wykorzystany → nie trzymamy go dalej
    done

    # przepisz mapę: nierozwiązane wpisy wracają do skrytki .maptmp,
    # wszystkie odczytane pliki map kasujemy
    if [ "${#kept_rel[@]}" -gt 0 ]; then
        {
            printf '%s\n' "$MAP_MARKER"
            for i in "${!kept_rel[@]}"; do
                printf '%s\t%s\n' "${kept_rel[i]}" "${kept_orig[i]}"
            done
        } > "$MAP_STAGING"
        for mf in "${map_files[@]}"; do
            [ "$mf" = "$MAP_STAGING" ] && continue
            rm -f -- "$mf"
        done
        echo "Zostało ${#kept_rel[@]} nierozwiązanych wpisów (zapisano w $MAP_STAGING)"
    else
        for mf in "${map_files[@]}"; do
            rm -f -- "$mf"
        done
        echo "Plik(i) mapy: wszystkie wpisy wykorzystane → usuwam"
    fi
fi

echo "Gotowe: naprawiono $n_ok, przywrócono nazw $n_name, pominięto $n_skip, błędy $n_err"


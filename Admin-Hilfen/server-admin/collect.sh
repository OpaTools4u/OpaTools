# ServerAdmin: sammelt Login-Fehlversuche aus den Logs (wird vom Klick-Tool und der Auto-Sperre benutzt)
# Erwartet: has(), mc(), Variablen NPM, JR (journalctl-Aufruf, ggf. mit sudo)
# Ausgabe: Zeilen "<quelle>\t<logzeile>" fuer attacks.py
sa_collect() {
  local H="$1" SRC=" $2 " m f
  case "$SRC" in *" ssh "*)
    $JR --since "-${H}h" -o short-iso -q --no-pager -u ssh -u sshd 2>/dev/null |
      grep -E 'Accepted |Failed |Invalid user |authenticating user|invalid user .*preauth' | sed 's/^/ssh\t/' ;;
  esac
  if has mailcow; then
    case "$SRC" in *" smtp "*)
      docker logs --since "${H}h" --timestamps "$(mc postfix)" 2>&1 | grep -E 'SASL .*authentication failed|sasl_username=' | sed 's/^/smtp\t/' ;;
    esac
    case "$SRC" in *" imap "*)
      docker logs --since "${H}h" --timestamps "$(mc dovecot)" 2>&1 | grep -E 'auth failed|-login: Login:' | sed 's/^/imap\t/' ;;
    esac
  else
    case "$SRC" in *" smtp "*|*" imap "*)
      m=$($JR --since "-${H}h" -o short-iso -q --no-pager -t postfix/smtpd -t postfix/submission/smtpd -t postfix/smtps/smtpd -t dovecot 2>/dev/null |
          grep -E 'SASL .*authentication failed|sasl_username=|auth failed|-login: Login:')
      if [ -z "$m" ]; then
        for f in /var/log/mail.log /var/log/maillog; do
          [ -r "$f" ] || continue
          m=$(tail -n 300000 "$f" | grep -E 'SASL .*authentication failed|sasl_username=|auth failed|-login: Login:'); break
        done
      fi
      printf '%s\n' "$m" | grep -E 'SASL|sasl_username=' | sed 's/^/smtp\t/'
      printf '%s\n' "$m" | grep -E 'auth failed|-login: Login:' | sed 's/^/imap\t/' ;;
    esac
  fi
  case "$SRC" in *" web "*)
    if [ -n "$NPM" ]; then
      docker exec "$NPM" sh -c 'tail -q -n 40000 /data/logs/proxy-host-*_access.log /data/logs/fallback_access.log 2>/dev/null' | sed 's/^/web\t/'
    fi ;;
  esac
}

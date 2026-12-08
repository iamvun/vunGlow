#!/bin/zsh
# Уведомления популярных приложений по очереди — посмотреть цвета иконок на своём экране.
# Запуск: tools/demo_notify.sh   (или свой список: tools/demo_notify.sh com.google.Gmail com.bybit.app)
if (( $# )); then
  apps=("$@")
else
  apps=(com.google.ios.youtube com.google.Gmail com.bybit.app net.whatsapp.WhatsApp ph.telegra.Telegraph
        com.burbn.instagram com.zhiliaoapp.musically com.openai.chat com.viber com.spotify.client)
fi
for a in $apps; do
  echo "→ $a"
  open "vunglow://debug/notify/$a"
  sleep 3.5
done

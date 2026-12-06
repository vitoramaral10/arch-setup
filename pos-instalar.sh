#!/usr/bin/env bash
# Segunda etapa, como seu usuário (não como root), no GNOME ou no console do servidor:
#   ./pos-instalar.sh
#
# Nos dois perfis: paru, Docker, SSH, Tailscale, Claude Code, Codex,
# ferramentas dos plugins, GitHub e ~/.claude. Só no desktop: Claude Desktop, Shelly,
# Chrome, Cowork, Flutter, SDK do Android e o visual do GNOME.
# O perfil vem de /etc/arch-setup-perfil, gravado pelo instalar.sh.
# Pode rodar de novo: cada passo pula o que já está feito.
#
# REVISAR=0 ./pos-instalar.sh  pula a revisão dos PKGBUILDs do AUR.
set -euo pipefail

REVISAR=${REVISAR:-1}
SDK="$HOME/Android/Sdk"
REPO_RAW="https://raw.githubusercontent.com/vitoramaral10/arch-setup/main"
PERFIL=$(cat /etc/arch-setup-perfil 2>/dev/null || echo desktop)

PACMAN=(
  github-cli jq unzip
  nodejs npm go gopls pyright typescript-language-server openai-codex
  # Sandbox do Claude Code
  bubblewrap socat
  docker docker-compose docker-buildx
  openssh tailscale
)
AUR=()
GRUPOS=docker

if [[ $PERFIL == desktop ]]; then
  PACMAN+=(
    jdk21-openjdk
    # Cowork (máquina virtual do Claude Desktop)
    qemu-system-x86 edk2-ovmf virtiofsd gjs
    # Visual do GNOME: compilar o Orchis e completar o CSS dele para o shell atual
    sassc python-gobject
    cups cups-filters
  )
  AUR=(claude-desktop google-chrome shelly-bin flutter-bin android-sdk-cmdline-tools-latest
    epson-inkjet-printer-escpr)
  GRUPOS=kvm,flutter,docker
fi

passo() { printf '\n\033[1;34m==> %s\033[0m\n' "$*"; }
aviso() { printf '\033[1;33m%s\033[0m\n' "$*"; }
erro() { printf '\033[1;31mErro: %s\033[0m\n' "$*" >&2; exit 1; }
tem() { command -v "$1" >/dev/null 2>&1; }

[[ $EUID -ne 0 ]] || erro "rode como seu usuário, não como root."
ping -c1 -W3 archlinux.org >/dev/null 2>&1 || erro "sem internet."

# Uma senha só: o sudo fica renovado enquanto o script roda.
sudo -v
while sudo -n true 2>/dev/null; do sleep 50; kill -0 "$$" 2>/dev/null || exit; done &

# --- Pacotes ------------------------------------------------------------------

passo "Pacotes dos repositórios oficiais"
sudo pacman -Syu --needed --noconfirm "${PACMAN[@]}"

if ! tem paru; then
  passo "Instalando o paru"
  tmp=$(mktemp -d)
  git clone --depth 1 https://aur.archlinux.org/paru-bin.git "$tmp/paru-bin"
  (cd "$tmp/paru-bin" && makepkg -si --noconfirm)
  rm -rf "$tmp"
fi

if [[ ${#AUR[@]} -gt 0 ]]; then
  passo "Pacotes do AUR: ${AUR[*]}"
  if [[ $REVISAR == 1 ]]; then
    echo "O paru mostra cada PKGBUILD para revisão. Confira as URLs de download."
    paru -S --needed "${AUR[@]}"
  else
    paru -S --needed --noconfirm --skipreview "${AUR[@]}"
  fi
fi

passo "Grupos ${GRUPOS//,/, }, linger e Docker"
sudo usermod -aG "$GRUPOS" "$USER"
sudo loginctl enable-linger "$USER"
# Logs dos containers com teto de 30 MB cada (3 arquivos de 10 MB).
if [[ ! -f /etc/docker/daemon.json ]]; then
  sudo mkdir -p /etc/docker
  echo '{ "log-driver": "json-file", "log-opts": { "max-size": "10m", "max-file": "3" } }' \
    | sudo tee /etc/docker/daemon.json >/dev/null
fi
# O socket sobe o daemon na primeira chamada do docker, sem pesar no boot.
sudo systemctl enable --now docker.socket

passo "Servidor SSH"
# Login por senha fica no padrão do Arch (ligado); root só entra com chave.
# O limit do ufw bloqueia quem tentar mais de 6 conexões em 30 segundos.
sudo systemctl enable --now sshd
sudo ufw limit 22/tcp >/dev/null

passo "Tailscale"
# As máquinas da tailnet acessam tudo; a rede local segue só com a porta 22.
sudo systemctl enable --now tailscaled
sudo ufw allow in on tailscale0 >/dev/null
if ! tailscale status >/dev/null 2>&1; then
  echo "Abra o link que aparecer e autorize esta máquina na sua conta."
  # --operator deixa usar o comando tailscale sem sudo.
  sudo tailscale up --operator="$USER" --hostname="$(cat /etc/hostname)"
fi

# --- Impressora (só no desktop) -------------------------------------------------

if [[ $PERFIL == desktop ]]; then
  passo "Impressora Epson L2150"
  sudo systemctl enable --now cups
  # A L2150 se anuncia como L3150 e não fala IPP (porta 631 fechada): porta 9100 com o driver escpr.
  # O IP vem do DHCP; reserve-o no roteador (MAC 50:57:9c:88:d3:e6).
  IMPRESSORA_IP=${IMPRESSORA_IP:-192.168.0.84}
  if lpstat -p Epson-L2150 >/dev/null 2>&1; then
    :
  elif timeout 2 bash -c "echo >/dev/tcp/$IMPRESSORA_IP/9100" 2>/dev/null; then
    sudo lpadmin -p Epson-L2150 -E -v "socket://$IMPRESSORA_IP:9100" -m lsb/usr/epson-inkjet-printer-escpr/Epson-L3150_Series-epson-escpr-en.ppd
    sudo lpadmin -d Epson-L2150
  else
    aviso "Epson fora do ar em $IMPRESSORA_IP: ligue-a e rode de novo (ou IMPRESSORA_IP=... ./pos-instalar.sh)."
  fi
fi

# --- GNOME (só no desktop) ------------------------------------------------------

if [[ $PERFIL == desktop ]]; then
  gsettings set org.gnome.desktop.interface show-battery-percentage true
  gsettings set org.gnome.desktop.peripherals.touchpad tap-to-click true
  # Parado 10 min: apaga a tela e bloqueia (o bloqueio imediato é o padrão), sem suspender na tomada.
  gsettings set org.gnome.desktop.session idle-delay 600
  gsettings set org.gnome.settings-daemon.plugins.power sleep-inactive-ac-type nothing

  # --- Visual do GNOME: Orchis --------------------------------------------------

  EXT_DIR="$HOME/.local/share/gnome-shell/extensions"
  EXTENSOES=(
    user-theme@gnome-shell-extensions.gcampax.github.com
    blur-my-shell@aunetx
    dash-to-dock@micxgx.gmail.com
    just-perfection-desktop@just-perfection
    # Bandeja de ícones: sem ela o Claude Desktop encerra ao perder a janela principal.
    appindicatorsupport@rgcjonas.gmail.com
  )
  ext_set() { gsettings --schemadir "$EXT_DIR/$1/schemas" set "${@:2}"; }

  passo "Extensões do GNOME: ${EXTENSOES[*]}"
  shell_ver=$(gnome-shell --version | grep -oE '[0-9]+' | head -1)
  for uuid in "${EXTENSOES[@]}"; do
    [[ -d $EXT_DIR/$uuid ]] && continue
    zip=$(mktemp --suffix=.zip)
    curl -fsSL -o "$zip" "https://extensions.gnome.org/download-extension/$uuid.shell-extension.zip?shell_version=$shell_ver" \
      && gnome-extensions install --force "$zip" \
      || aviso "$uuid ainda não tem versão para o GNOME $shell_ver."
    rm -f "$zip"
  done
  # No Wayland a extensão nova só carrega no próximo login; por isso a lista vai direto no gsettings.
  instaladas=(); for uuid in "${EXTENSOES[@]}"; do [[ -d $EXT_DIR/$uuid ]] && instaladas+=("$uuid"); done
  juntar='import ast, sys; l = ast.literal_eval(sys.argv[1].removeprefix("@as ")); print(l + [u for u in sys.argv[2:] if u not in l])'
  gsettings set org.gnome.shell enabled-extensions \
    "$(python3 -c "$juntar" "$(gsettings get org.gnome.shell enabled-extensions)" "${instaladas[@]}")"
  gsettings set org.gnome.shell disable-user-extensions false

  if [[ ! -d ~/.themes/Orchis-Dark || ! -d ~/.local/share/icons/Tela-circle-dark ]]; then
    passo "Tema Orchis (claro e escuro) e ícones Tela-circle"
    tmp=$(mktemp -d)
    git clone -q --depth 1 https://github.com/vinceliuice/Orchis-theme "$tmp/orchis"
    git clone -q --depth 1 https://github.com/vinceliuice/Tela-circle-icon-theme "$tmp/tela"
    # dock: estilo da Dash to Dock (o script renomeia o stylesheet.css dela para .bak).
    # submenu: submenus das configurações rápidas opacos, sem texto apagado.
    (cd "$tmp/orchis" && ./install.sh -c light dark -s standard -i arch --tweaks dock submenu >/dev/null)
    (cd "$tmp/tela" && ./install.sh standard >/dev/null)
    mkdir -p ~/.local/share/backgrounds
    cp "$tmp/orchis/wallpaper/4k.jpg" ~/.local/share/backgrounds/orchis-4k.jpg
    rm -rf "$tmp"
  fi

  passo "Completando o Orchis para o GNOME $shell_ver e ligando o claro/escuro"
  mkdir -p ~/.local/bin ~/.config/systemd/user
  for f in orchis-completar-51 orchis-segue-tema; do
    curl -fsSL "$REPO_RAW/gnome/$f" -o ~/.local/bin/$f
    chmod +x ~/.local/bin/$f
  done
  curl -fsSL "$REPO_RAW/gnome/orchis-segue-tema.service" -o ~/.config/systemd/user/orchis-segue-tema.service
  # O Orchis só vai até o shell 48; o script traz do tema padrão as regras das peças que faltam.
  for t in Orchis-Dark Orchis-Light; do python3 -I ~/.local/bin/orchis-completar-51 "$t"; done
  systemctl --user daemon-reload
  systemctl --user enable orchis-segue-tema >/dev/null 2>&1
  # Uma rodada agora aplica o tema certo; o serviço segue o botão a partir do login.
  timeout 3 ~/.local/bin/orchis-segue-tema >/dev/null || true

  wall="file://$HOME/.local/share/backgrounds/orchis-4k.jpg"
  gsettings set org.gnome.desktop.background picture-uri "$wall"
  gsettings set org.gnome.desktop.background picture-uri-dark "$wall"
  gsettings set org.gnome.desktop.interface icon-theme Tela-circle-dark
  if [[ -d $EXT_DIR/dash-to-dock@micxgx.gmail.com ]]; then
    ext_set dash-to-dock@micxgx.gmail.com org.gnome.shell.extensions.dash-to-dock dock-position BOTTOM
    ext_set dash-to-dock@micxgx.gmail.com org.gnome.shell.extensions.dash-to-dock dash-max-icon-size 40
    ext_set dash-to-dock@micxgx.gmail.com org.gnome.shell.extensions.dash-to-dock intellihide true
    # O padrão (FOCUS_APPLICATION_WINDOWS) deixa o dock por cima de janela de outro app.
    ext_set dash-to-dock@micxgx.gmail.com org.gnome.shell.extensions.dash-to-dock intellihide-mode ALL_WINDOWS
    ext_set dash-to-dock@micxgx.gmail.com org.gnome.shell.extensions.dash-to-dock show-trash false
    ext_set dash-to-dock@micxgx.gmail.com org.gnome.shell.extensions.dash-to-dock show-mounts false
  fi
  if [[ -d $EXT_DIR/blur-my-shell@aunetx ]]; then
    # Sem isso o desfoque retangular cobre o painel em pílula do Orchis.
    ext_set blur-my-shell@aunetx org.gnome.shell.extensions.blur-my-shell.panel corner-radius 19
    ext_set blur-my-shell@aunetx org.gnome.shell.extensions.blur-my-shell.panel override-background false
  fi
fi

# --- Shell ----------------------------------------------------------------------

passo "Variáveis no ~/.bashrc"
if ! grep -q '# arch-setup' ~/.bashrc 2>/dev/null; then
  cat >>~/.bashrc <<'EOF'

# arch-setup
export PATH="$HOME/.local/bin:$PATH"
export ANDROID_HOME="$HOME/Android/Sdk"
export PATH="$ANDROID_HOME/cmdline-tools/latest/bin:$ANDROID_HOME/platform-tools:$PATH"
export CHROME_EXECUTABLE=/usr/bin/google-chrome-stable
EOF
fi
export PATH="$HOME/.local/bin:$PATH"

# --- Claude Code CLI ------------------------------------------------------------

if ! tem claude; then
  passo "Instalando o Claude Code CLI"
  curl -fsSL https://claude.ai/install.sh | bash
fi

# --- GitHub ---------------------------------------------------------------------

passo "GitHub"
if ! gh auth status >/dev/null 2>&1; then
  echo "Na pergunta da chave SSH, responda Yes e dê o nome da máquina como título."
  gh auth login --git-protocol ssh --web
fi
gh auth setup-git

if [[ -z $(git config --global user.name || true) ]]; then
  nome=$(gh api user -q '.name // empty' 2>/dev/null || true)
  read -r -p "Nome nos commits [${nome}]: " r; git config --global user.name "${r:-$nome}"
fi
if [[ -z $(git config --global user.email || true) ]]; then
  email=$(gh api user -q '.email // empty' 2>/dev/null || true)
  read -r -p "E-mail nos commits [${email}]: " r; git config --global user.email "${r:-$email}"
fi
git config --global init.defaultBranch main

# --- ~/.claude ------------------------------------------------------------------

CONFIG_REPO=${CONFIG_REPO:-"$(gh api user -q .login)/skills"}
if [[ ! -d ~/.claude/.git ]] && gh repo view "$CONFIG_REPO" >/dev/null 2>&1; then
  passo "Trazendo $CONFIG_REPO para o ~/.claude"
  # O ~/.claude pode já ter estado de runtime do Claude; o .gitignore do repo
  # cobre essas pastas, então o checkout entra por cima sem conflito.
  mkdir -p ~/.claude
  git -C ~/.claude init -q -b main
  git -C ~/.claude remote add origin "git@github.com:$CONFIG_REPO.git"
  git -C ~/.claude fetch -q origin main
  git -C ~/.claude checkout -q -t origin/main
fi
sync_bin=~/.claude/configsync/dist/claude-config-sync-linux-amd64
if [[ -x $sync_bin ]] && ! systemctl --user is-enabled claude-config-sync.timer >/dev/null 2>&1; then
  passo "Agendando o claude-config-sync"
  "$sync_bin" instalar
fi

# --- Codex ----------------------------------------------------------------------

if ! codex login status >/dev/null 2>&1; then
  passo "Login no Codex"
  codex login || aviso "Login do Codex ficou para depois: rode codex login."
fi

# --- Android SDK e Flutter (só no desktop) --------------------------------------

if [[ $PERFIL == desktop ]]; then
  if [[ ! -d $SDK/platform-tools ]]; then
    passo "SDK do Android em $SDK (responda y na licença)"
    /opt/android-sdk/cmdline-tools/latest/bin/sdkmanager --sdk_root="$SDK" \
      "cmdline-tools;latest" "platform-tools" "platforms;android-36" "build-tools;36.0.0"
  fi
  # Antes do próximo login o grupo flutter ainda não vale; o flutter-bin cai no unionfs e funciona igual.
  flutter config --android-sdk "$SDK" >/dev/null
fi

# --- Claude Remote Control ------------------------------------------------------

# Sessões do Claude neste notebook, abertas de claude.ai/code ou do celular.
# Fica habilitado mas parado: antes ele precisa do login do CLI e da confiança
# em ~/Projetos, as duas coisas feitas à mão no fim.
passo "Serviço claude-remote-control"
mkdir -p ~/Projetos ~/.config/systemd/user
cat >~/.config/systemd/user/claude-remote-control.service <<'EOF'
[Unit]
Description=Claude Remote Control
After=network-online.target

[Service]
WorkingDirectory=%h/Projetos
# Sem dormir enquanto o serviço estiver no ar: tampa fechada não suspende.
ExecStart=/usr/bin/systemd-inhibit --what=sleep:handle-lid-switch --mode=block --who=claude-remote-control --why="acesso remoto" %h/.local/bin/claude remote-control --permission-mode auto
Restart=always
RestartSec=10

[Install]
WantedBy=default.target
EOF
systemctl --user daemon-reload
systemctl --user enable claude-remote-control >/dev/null 2>&1

# --- Fim ------------------------------------------------------------------------

passo "Pronto"
if [[ $PERFIL == desktop ]]; then
  echo "Saia e entre de novo na sessão do GNOME, para valerem os grupos kvm, flutter e docker."
else
  echo "Saia e entre de novo (no console ou por SSH), para valer o grupo docker."
fi
cat <<'EOF'
Depois:
  cd ~/Projetos && claude   # login, plugins e confiança na pasta (/exit no fim)
  claude remote-control     # responda y, espere a sessão subir e saia com Ctrl+C
  systemctl --user start claude-remote-control
EOF
if [[ $PERFIL == desktop ]]; then echo "  flutter doctor            # tudo deve aparecer com ✓"; fi

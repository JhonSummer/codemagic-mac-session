#!/bin/bash
# Goop <-> Muse bridge: inspect muse auth, test key, run LiteLLM on 127.0.0.1:4000, arm wipe timer.
export PATH="$HOME/.local/bin:$PATH"
LOG=/tmp/bridge.log; exec > >(tee -a $LOG) 2>&1
echo "== muse status"; muse --version; (muse auth status 2>&1 || muse whoami 2>&1) | head -20
A="${XDG_CONFIG_HOME:-$HOME/.config}/muse"; echo "== files in $A"; ls -la "$A" 2>&1
KEY=$(python3 - "$A" <<'PY'
import json,os,sys,glob
best=None
def walk(o,p=""):
    global best
    if isinstance(o,dict):
        for k,v in o.items(): walk(v,p+"."+k)
    elif isinstance(o,list):
        for i,v in enumerate(o): walk(v,p+f"[{i}]")
    elif isinstance(o,str):
        sys.stderr.write(f"field {p}: len={len(o)} prefix={o[:4]}...\n")
        if (o.startswith("LLM_") or o.startswith("LLM|")) and best is None: best=o
for f in glob.glob(os.path.join(sys.argv[1],"**","*.json"),recursive=True):
    sys.stderr.write(f"file {f}\n")
    try: walk(json.load(open(f)))
    except Exception as e: sys.stderr.write(f"  unreadable {e}\n")
print(best or "")
PY
)
if [ -z "$KEY" ]; then echo "!! no LLM key found in muse auth files (see field list above). Stopping."; exit 1; fi
echo "== found LLM key (len ${#KEY})"
TOK=$(python3 -c "import json,os;d=json.load(open(os.path.expanduser('~/.config/muse/auth.json')));print(d['providers']['meta'].get('access_token',''))")
echo "== direct API test with oauth access_token (muse-spark-1.3)"; curl -s -m 60 https://api.meta.ai/v1/chat/completions -H "Authorization: Bearer $TOK" -H 'Content-Type: application/json' -d '{"model":"muse-spark-1.3","messages":[{"role":"user","content":"say hi in 3 words"}],"max_tokens":20}' | head -c 400; echo
for m in muse-spark-1.3-contributor muse-spark-1.3; do
  echo "== direct API test $m"
  curl -s -m 60 https://api.meta.ai/v1/chat/completions -H "Authorization: Bearer $KEY" -H 'Content-Type: application/json' \
   -d "{\"model\":\"$m\",\"messages\":[{\"role\":\"user\",\"content\":\"say hi in 3 words\"}],\"max_tokens\":20}" | head -c 400; echo
done
echo "== installing uv + litellm"
command -v uv >/dev/null || curl -LsSf https://astral.sh/uv/install.sh | sh >/dev/null
export PATH="$HOME/.local/bin:$HOME/.cargo/bin:$PATH"
mkdir -p ~/goop-bridge && cd ~/goop-bridge
cat > config.yaml <<Y
model_list:
  - model_name: muse-spark-1.3-contributor
    litellm_params: {model: meta/muse-spark-1.3-contributor, api_key: os.environ/META_API_KEY}
  - model_name: muse-spark-1.3
    litellm_params: {model: meta/muse-spark-1.3, api_key: os.environ/META_API_KEY}
general_settings: {master_key: sk-goop-local}
Y
pkill -f "litellm --config" 2>/dev/null
META_API_KEY="$KEY" nohup uvx --from 'litellm[proxy]' litellm --config config.yaml --host 127.0.0.1 --port 4000 > ~/goop-bridge/litellm.log 2>&1 &
for i in $(seq 1 90); do curl -s -m 2 http://127.0.0.1:4000/health/liveliness >/dev/null && break; sleep 2; done
echo "== proxy models"; curl -s -m 10 http://127.0.0.1:4000/v1/models -H 'Authorization: Bearer sk-goop-local' | head -c 400; echo
for m in muse-spark-1.3-contributor muse-spark-1.3; do echo "== proxy test $m"
 curl -s -m 60 http://127.0.0.1:4000/v1/chat/completions -H 'Authorization: Bearer sk-goop-local' -H 'Content-Type: application/json' \
  -d "{\"model\":\"$m\",\"messages\":[{\"role\":\"user\",\"content\":\"say hi in 3 words\"}],\"max_tokens\":20}" | head -c 400; echo; done
echo "== arming wipe"
cat > ~/wipe.sh <<'W'
#!/bin/bash
export PATH="$HOME/.local/bin:$PATH"
D="${XDG_CONFIG_HOME:-$HOME/.config}/muse"
if [ "$1" = dry ]; then echo "$(date -u) DRY RUN would: muse logout; rm -rf $D ~/goop-bridge; pkill litellm" >> /tmp/wipe.log; exit; fi
muse logout >> /tmp/wipe.log 2>&1; pkill -f "litellm --config"; rm -rf "$D" ~/goop-bridge
echo "$(date -u) WIPED; muse dir exists? $( [ -e "$D" ] && echo yes || echo no)" >> /tmp/wipe.log
W
chmod +x ~/wipe.sh
nohup sh -c 'sleep 5; ~/wipe.sh dry' >/dev/null 2>&1 &
T=$(( $(date -j -u -f "%Y-%m-%d %H:%M" "$(date -u +%Y-%m-%d) 10:15" +%s) - $(date -u +%s) ))
nohup sh -c "sleep $T; ~/wipe.sh" >/dev/null 2>&1 &
sleep 7; echo "== wipe log (dry run should appear)"; cat /tmp/wipe.log; echo "real wipe fires in $T s (10:15 UTC = 3:45 PM IST)"
echo "== DONE"

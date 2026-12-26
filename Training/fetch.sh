A=$(stat -f %z model/model.safetensors); T=117529600; N=8; P=$(( (T-A)/N+1 ))
for i in 0 1 2 3 4 5 6 7; do s=$((A+i*P)); e=$((s+P-1)); [ $e -ge $T ] && e=$((T-1)); curl -sfL --retry 5 -r $s-$e https://huggingface.co/cointegrated/rubert-tiny2/resolve/main/model.safetensors -o model/part$i & done; wait
for i in 0 1 2 3 4 5 6 7; do cat model/part$i >> model/model.safetensors; done; rm model/part?; shasum -a 256 model/model.safetensors > model/.done

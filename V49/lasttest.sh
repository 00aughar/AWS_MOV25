#!/bin/bash
# lasttest.sh - Simulerar manadsskiftet: belastar CPU pa alla webbservrar sa att gruppen skalar ut.
# Kor i Git Bash pa din dator:
#   bash V49/lasttest.sh        (15 minuter)
#   bash V49/lasttest.sh 10     (10 minuter)
# Folj forloppet pa dashboarden nordvik-drift. Avbryt: bash V49/anslut.sh alla "pkill yes"

DIR="$(cd "$(dirname "$0")" && pwd)"
MIN="${1:-15}"
echo "Startar last i $MIN minuter pa alla webbservrar, $(date +%H:%M:%S)"
bash "$DIR/anslut.sh" alla "for i in \$(seq 1 \$(nproc)); do nohup timeout $((MIN * 60)) yes >/dev/null 2>&1 & done; echo \"last startad pa \$(hostname)\""
echo "Folj CPU, antal servrar och larmet nordvik-cpu-hog pa dashboarden nordvik-drift."

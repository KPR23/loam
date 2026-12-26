git init -q --bare "$PWD/.git/origin.git"
git remote add origin "$PWD/.git/origin.git"
git push -q -u origin main
git rev-parse HEAD > .git/start-main

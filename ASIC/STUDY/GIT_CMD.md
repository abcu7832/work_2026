# Git 명령어

> ***강제푸시 금지***
> 브랜치 삭제하고 다시 생성한 다음 커밋

## 0. 환경 구축

| 명령어 | 설명 |
|---|---|
| `git clone <저장소 URL>` | 처음으로 원격 저장소를 내 컴퓨터에 복사해올 때 사용 |
| `git clone <저장소 URL> 원하는폴더명` | 폴더 이름을 직접 지정하고 싶은 경우 |
| `git pull origin 브랜치` | 원격 저장소에 업데이트된 내용을 내 로컬로 가져올 때 사용 |

> `git pull`을 실행하기 전에 로컬 변경사항 존재하면 충돌 발생 가능, git stash로 임시 저장해야함.

---

## 1. 브랜치 (Branch)

| 명령어 | 설명 |
|---|---|
| `git branch` | 로컬 브랜치 목록 확인 |
| `git branch -a` | 로컬 + 원격 브랜치 전부 확인 |
| `git branch <이름>` | 새 브랜치 생성 (이동 X) |
| `git branch -d <이름>` | 브랜치 삭제 |
| `git branch -D <이름>` | 브랜치 강제 삭제 |
| `git branch -m <새이름>` | 현재 브랜치 이름 변경 |
| `git branch -f <옮기려는 브랜치 이름> <목표 커밋>` | 브랜치 이동 |
| `git branch -u <원격> <브랜치>` | 브랜치가 원격을 추적하도록 설정 |
| `git push origin --delete <이름>` | 원격 브랜치 삭제 |

---

## 2. Checkout 옵션 정리

| 명령어 | 설명 |
|---|---|
| `git checkout <브랜치>` | 브랜치 이동 |
| `git checkout -b <새브랜치>` | 브랜치 생성 + 바로 이동 |
| `git checkout -b <새브랜치> <시작점>` | 특정 커밋/브랜치/태그를 기준으로 새 브랜치 생성 |
| `git checkout <커밋해시> -- <파일>` | 특정 과거 커밋 시점의 파일 내용만 가져오기 |
| `git checkout <커밋해시>` | 특정 커밋으로 이동 (⚠️ detached HEAD 상태 — 브랜치 아님, 뒤에서 설명) |
| `git checkout .` | 현재 디렉토리의 모든 수정사항 되돌리기 (= `git restore .`) |
| `git checkout origin/<브랜치> -- <파일>` | 원격 브랜치 기준으로 특정 파일만 가져오기 |

**`--`의 의미**: `<파일>` 앞의 `--`는 "이건 브랜치 이름이 아니라 파일 경로다"라고 git에게 명시하는 구분자. `main`이라는 이름의 파일과 `main` 브랜치가 동시에 있으면 헷갈릴 수 있어서 안전하게 구분해줌. 파일명이 브랜치명과 겹치지 않으면 생략 가능한 경우도 있지만, 습관적으로 붙이는 걸 권장.

**Detached HEAD란?**
```bash
git checkout a1b2c3d   # 특정 커밋 해시로 이동
```
이러면 브랜치가 아니라 **커밋 자체**를 가리키는 상태가 됨(`HEAD`가 브랜치를 안 가리키고 커밋에 바로 붙음). 여기서 커밋하면 어느 브랜치에도 속하지 않아서, 나중에 다른 브랜치로 이동하면 **그 커밋들을 잃어버릴 수 있음**(reflog로 복구는 가능). 과거 코드를 잠깐 확인만 하고 수정은 안 할 때 쓰는 용도. 뭔가 고치고 싶으면 `git checkout -b <새브랜치>`로 바로 브랜치를 만들어서 안전하게 작업.

**정리**: 헷갈리면 앞으로는 브랜치 이동엔 `switch`, 파일 되돌리기엔 `restore`를 쓰는 게 의미가 더 명확함. `checkout`은 "옛날 방식 / 아직도 통용되는 만능 명령어" 정도로 이해하면 됨.

---

## 3. 병합 (Merge) vs 리베이스 (Rebase)

| 명령어 | 설명 |
|---|---|
| `git merge <브랜치>` | 현재 브랜치에 다른 브랜치 병합 (커밋 히스토리 그대로 보존, merge 커밋 생성) |
| `git rebase <브랜치>` | 현재 브랜치의 커밋들을 대상 브랜치 위로 재배치 (히스토리 일직선으로 정리) |
| `git rebase -i HEAD~n` | 최근 n개 커밋을 대화형으로 수정 (합치기, 순서변경, 메시지 수정 등) |
| `git rebase --continue` | 충돌 해결 후 리베이스 계속 |
| `git rebase --abort` | 리베이스 중단하고 원상복구 |

**언제 뭘 쓰나?**
- 공유 브랜치(main 등)에 합칠 땐 `merge` (히스토리 안전)
- 내 로컬 작업 브랜치를 깔끔하게 정리할 땐 `rebase` (이미 push해서 남들이 받아간 커밋은 rebase 금지 — 히스토리가 꼬임)

---

## 4. 스태시 (Stash) — 작업 임시 저장

| 명령어 | 설명 |
|---|---|
| `git stash` | 현재 변경사항 임시 저장하고 작업 트리 깨끗하게 |
| `git stash list` | 저장된 스태시 목록 |
| `git stash pop` | 가장 최근 스태시 복원 + 목록에서 제거 |
| `git stash apply` | 스태시 복원 (목록엔 남김) |
| `git stash drop` | 특정 스태시 삭제 |
| `git stash -u` | untracked 파일까지 포함해서 저장 |

---

## 5. 되돌리기 (Reset / Revert / Restore)

| 명령어 | 설명 |
|---|---|
| `git restore <파일>` | 파일을 마지막 커밋 상태로 복원 (working directory만) |
| `git restore --staged <파일>` | staging 취소 |
| `git reset --soft HEAD~1` | 커밋만 취소, 변경사항은 staged 상태로 유지 |
| `git reset --mixed HEAD~1` | 커밋 + staging 취소, 변경사항은 working directory에 남음 (기본값) |
| `git reset --hard HEAD~1` | 커밋 + 변경사항 전부 삭제 (⚠️ 복구 어려움) |
| `git revert <커밋해시>` | 해당 커밋을 취소하는 새 커밋 생성 (히스토리 보존, 공유 브랜치에 안전) |

**핵심 차이**: `reset`은 히스토리를 지워버리고, `revert`는 취소 기록을 새로 남김. 이미 push한 커밋은 `revert` 사용 권장.
reset은 로컬 내용을 원복하고 싶은 경우, revert는 원격으로 올라간 내용을 이전으로 원복하여 기록에 남김.
reset은 브랜치가 커밋 사이를 이동하는 수단으로도 사용됨. ex) git reset --hard 커밋
---

## 6. 히스토리 / 비교 확인

| 명령어 | 설명 |
|---|---|
| `git log --oneline` | 커밋을 한 줄씩 간략히 |
| `git log --oneline --graph --all` | 브랜치 구조 그래프로 시각화 |
| `git diff` | working directory vs staging 비교 |
| `git diff --staged` | staging vs 마지막 커밋 비교 |
| `git diff <브랜치1> <브랜치2>` | 브랜치 간 차이 비교 |
| `git show <커밋해시>` | 특정 커밋의 상세 내용 |

---

## 7. 원격 저장소 (Remote)

| 명령어 | 설명 |
|---|---|
| `git remote -v` | 연결된 원격 저장소 목록 |
| `git fetch` | 원격 변경사항 가져오기 (병합은 안 함) |

---

## 8. 충돌 해결 (Conflict)

```
<<<<<<< HEAD
내 브랜치 내용
=======
상대 브랜치 내용
>>>>>>> 브랜치명
```

1. 충돌 파일 열어서 원하는 내용으로 직접 수정
2. `<<<<<<<`, `=======`, `>>>>>>>` 마커 삭제
3. `git add <파일>`
4. merge 중이면 `git commit`, rebase 중이면 `git rebase --continue`

---

## 9. 커밋 합치기 (Squash)

**방법 1: `rebase -i` (커밋 여러 개 → 1개로)**

```bash
git rebase -i HEAD~3   # 최근 3개 커밋 합치기
```

**방법 2: `merge --squash` (브랜치 전체 → 1개 커밋으로 병합)**

```bash
git merge --squash feature-branch
git commit -m "feature 전체를 하나로"
```

#### 커밋 메시지 참고

| 커밋 메시지 타입 | 설명 |
|---|---|
| feat | 새로운 기능 추가 |
| fix | 버그 수정 |
| docs | 문서 수정 |
| style | 코드 스타일 수정 (기능 변경 없음) |
| refactor | 코드 구조 개선 |
| test | 테스트 코드 추가 |
| chore | 기타 작업 (빌드 설정 등) |

**언제 쓰나**: PR 올리기 전 "WIP", "오타 수정" 같은 지저분한 커밋들을 의미 있는 단위로 정리할 때.

**⚠️ 주의**: 이미 push해서 남이 pull 받아간 커밋은 squash(=rebase) 하면 안 됨 — 히스토리가 바뀌어서 충돌 발생. 아직 push 안 한 로컬 커밋만 안전하게 정리.

---

## 11. 기타 실무 유용 명령어

| 명령어 | 설명 |
|---|---|
| `git commit --amend` | 마지막 커밋 메시지/내용 수정 |
| `git reflog` | HEAD 이동 히스토리 (실수로 날린 커밋 복구 시 생명줄) |

---

## 💡 자주 하는 실수 체크리스트

- [ ] 뭔가 잘못됐을 때 → 패닉하지 말고 `git reflog`부터 확인

#### 커밋 메시지 수정할때

```
로컬 상태 확인
: 원격 브랜치를 지우기 전에 로컬에 올릴 내용이 다 있는지 먼저 확인하세요. 지운 뒤에는 원격 쪽 커밋을 다시 받아오기 번거로워요.
git branch --show-current
git fetch origin
git --no-pager log --oneline -3
git --no-pager diff --stat origin/dev_mipi

원격 브랜치 삭제
git push origin --delete dev_mipi

같은 이름으로 다시 푸시
git push -u origin dev_mipi

알아둘 점
git fetch origin --prune
git checkout dev_mipi
git reset --hard origin/dev_mipi
```

git checkout HEAD~
git branch -f main HEAD~3
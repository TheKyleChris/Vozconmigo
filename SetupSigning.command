#!/bin/bash
# Compatible with macOS Bash 3.2. Read the project and stashes without applying them.
set -eu
cd "$(dirname "$0")"
project=Vozconmigo.xcodeproj/project.pbxproj
local_file=LocalSigning.xcconfig
if [[ -e "$local_file" || -L "$local_file" ]]; then
    echo "이미 설정 파일이 있습니다. 팀을 바꾸려면 $local_file 파일을 직접 수정하세요."
    exit 0
fi
if ! git check-ignore -q -- "$local_file"; then
    echo "Git 제외 설정을 확인할 수 없어 저장하지 않았습니다." >&2
    exit 1
fi

find_teams() {
    grep -Eo 'DEVELOPMENT_TEAM(\[[^]]+\])?"?[[:space:]]*=[[:space:]]*"?[A-Z0-9]{10}"?[[:space:]]*;' |
        sed -E 's/^.*=[[:space:]]*"?([A-Z0-9]{10})"?[[:space:]]*;$/\1/' | sort -u
}

teams=$(find_teams < "$project")
if [[ -z "$teams" ]]; then
    while read -r revision; do
        teams=$(git show "$revision:$project" 2>/dev/null | find_teams)
        [[ -z "$teams" ]] || break
    done < <(git stash list --format='%H')
fi
if [[ "$teams" =~ ^[A-Z0-9]{10}$ ]]; then
    read -r -p "찾은 개발 팀 $teams 을 쓰려면 Enter, 다른 팀이면 Team ID를 입력하세요. " team
    team=${team:-$teams}
else
    if [[ -n "$teams" ]]; then
        printf '발견한 팀 목록\n%s\n' "$teams"
    fi
    echo "Xcode에서 앱 타깃의 Build Settings → Development Team에 표시된 10자리 Team ID를 사용하세요."
    read -r -p "Team ID (비밀번호 입력 금지) " team
fi
if [[ ! "$team" =~ ^[A-Z0-9]{10}$ ]]; then
    echo "영문 대문자와 숫자로 된 10자리 ID가 필요합니다. 저장하지 않았습니다." >&2
    exit 1
fi
umask 077
set -C
printf 'DEVELOPMENT_TEAM = %s\n' "$team" > "$local_file"
echo "저장 완료. Xcode에서 프로젝트를 다시 열고 ⌘R로 실행하세요."
if [[ -n "$(find_teams < "$project")" ]]; then
    echo "프로젝트에 직접 지정된 팀도 있습니다. 이 변경을 Stash하면 로컬 설정을 적용할 수 있습니다."
fi

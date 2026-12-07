# Symbol Link copy
cp -a source_dir/ target_dir/

# Symbol Link Check
ls -al dir/

# tar.gz 압축해제
tar -xzvf 파일명.tar.gz
tar -xzvf 파일명.tar.gz -C /원하는/경로

# zip 압축해제
unzip 파일명.zip
unzip 파일명.zip -d /원하는/경로

# 루프백 NOR bin파일
make -j$(nproc)

# 디렉토리 연결 (link)
ln -s SRC DES

# find
find . -name "file.txt"  # 현재 디렉토리부터 이름으로 검색
cf) -iname : 대소문자 구분 없이

## 조합
### .txt 파일들 중에서 "단어" 포함된 파일 찾기
find . -name "*.txt" -exec grep -l "단어" {} \;

### xargs와 조합 (더 빠름)
find . -name "*.txt" | xargs grep -l "단어"

# grep
grep "찾을단어" file.txt  # # 파일 하나에서 단어 검색

# gcc 컴파일
gcc main.c -o main

# VSCODE 현재 띄워진 파일 닫기
ctrl + w

# 파이썬 가상환경
생성: python3 -m venv (원하는 이름)
활성화: source 가상환경이름/bin/activate
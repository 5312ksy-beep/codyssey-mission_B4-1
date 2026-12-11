# B4-1 · 컴퓨터가 알아서 자기 상태를 점검하게 만들기

제공된 Agent 앱을 일반 계정으로 실행하고, Ubuntu에서 SSH·UFW·디렉토리 권한을 구성한다. Bash로 앱의 프로세스와 TCP 리스너를 검사하고 리소스 사용률을 매분 기록한다.

## 제출 파일

- [요구사항 수행 내역서](수행_내역서.md) · 설정, 증거, 항목 1–4 설명
- [monitor.sh](bin/monitor.sh) · 상태 검사, 자원 측정, 로그 추가와 용량 관리
- [setup.sh](setup.sh) · 실습 VM 구성
- [report.sh](bin/report.sh) · 보너스 1 통계 리포트
- [archive.sh](bin/archive.sh) · 보너스 2 시간 기반 아카이브

## 재현

Ubuntu 22.04 LTS 실습 VM의 콘솔에서 이 저장소 폴더로 이동해 실행한다. 설치 중 SSH가 TCP 20022로 바뀌므로 VM 화면이나 가상 콘솔에서 진행한다. 앱은 과제 플랫폼에서 받은 Linux 실행 파일을 사용한다.

```bash
sudo bash setup.sh --lab-vm vendor/agent-app/agent-app-linux-x86
# ARM64 Linux에서는 agent-app-linux-arm64 파일을 사용한다.
sudo journalctl -u agent-app.service -b --no-pager -o cat
sudo -u agent-admin /home/agent-admin/agent-app/bin/monitor.sh
sudo -u agent-admin /home/agent-admin/agent-app/bin/report.sh
```

원본 앱은 로컬 과제 폴더의 `vendor/agent-app/`에 둔다. GitHub에서 소스 코드를 받은 경우 과제 플랫폼에서 앱을 받아 같은 경로에 배치한다.

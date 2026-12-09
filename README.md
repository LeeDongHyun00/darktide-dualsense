# Darktide DualSense

[![한국어](https://img.shields.io/badge/언어-한국어-blue?style=for-the-badge)](README.md)
[![English](https://img.shields.io/badge/Language-English-lightgrey?style=for-the-badge)](README.en.md)

Warhammer 40,000: Darktide PC(Steam)판에서 PS5판의 DualSense 기능(적응형 트리거, 햅틱 진동)을 쓸 수 있게 하는 오픈소스 모드입니다.

> **상태: 설계 단계.** 아직 설치해서 쓸 수 있는 배포물은 없습니다.

## 목표

| 단계 | 내용 | 연결 |
|---|---|---|
| 1단계 | 적응형 트리거: 무기별 저항, 발사 진동, 체인 무기 회전, 잔탄 표현 | USB |
| 2단계 | 손잡이 햅틱 진동 | USB |
| 3단계 | 무선 지원 | Bluetooth |

## 원칙

- 게임 코드와 자산은 이 저장소에 넣지 않습니다.
- 출력만 합니다. 게임 상태, 진행, 다른 플레이어에게 영향을 주지 않습니다.
- 1단계 배포물은 Lua 파일뿐입니다. 실행 파일, DLL, 관리자 권한이 필요 없습니다.
- 게임이 업데이트되어 맞지 않는 기능은 게임을 멈추지 않고 그 기능만 스스로 꺼집니다.

## 요구 사항 (예정)

- Darktide Steam판
- [Darktide Mod Loader](https://github.com/Darktide-Mod-Framework/Darktide-Mod-Loader)와 [Darktide Mod Framework](https://github.com/Darktide-Mod-Framework/Darktide-Mod-Framework)
- DualSense 컨트롤러 (1단계는 USB 연결)

## 라이선스

MIT 라이선스로 공개할 예정입니다.

이 프로젝트는 Fatshark 또는 Sony Interactive Entertainment와 관련이 없습니다. Warhammer 40,000: Darktide는 Fatshark와 Games Workshop의 상표이고, DualSense는 Sony Interactive Entertainment의 상표입니다.

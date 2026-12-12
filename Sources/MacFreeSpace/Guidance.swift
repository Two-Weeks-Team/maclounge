import Foundation

struct Guidance {
    let purpose: String
    let impact: String
    let next: String
    let symbol: String

    init(_ group: ReportGroup, korean: Bool) {
        let copy: (String, String, String, String, String, String, String)
        switch group.id {
        case "backups":
            copy = ("이전 상태로 돌아가기 위한 백업으로 분류했습니다.", "보관 지점을 없애면 해당 시점으로 돌아갈 수 없습니다.", "보존 정책과 다른 복원본을 확인하세요.", "Copies kept to return to an earlier state.", "Removing a restore point can make that state unrecoverable.", "Check retention rules and independent copies.", "externaldrive.badge.timemachine")
        case "recovery":
            copy = ("실패한 작업이나 배포를 복구하는 자료로 보입니다.", "장애 때 돌아갈 버전이나 자료를 잃을 수 있습니다.", "복구 절차에서 참조하는 위치인지 확인하세요.", "Files that may support recovery after a failed job or release.", "You may lose a version or data needed during an incident.", "Check references in the recovery procedure.", "arrow.counterclockwise")
        case "system-data", "system-variable", "shared-library":
            copy = ("macOS와 여러 앱이 함께 쓰는 영역입니다.", "변경하면 시스템이나 앱 실행에 영향을 줄 수 있습니다.", "운영체제나 해당 앱의 관리 기능을 이용하세요.", "An area used by macOS and shared applications.", "Changes may affect system or application behavior.", "Use the operating system or owning app to manage it.", "gearshape")
        case "ai-history", "ai-profiles":
            copy = ("AI 도구의 작업 기록이나 설정으로 분류했습니다.", "대화와 작업을 이어가거나 설정을 복구하기 어려워질 수 있습니다.", "재개할 세션과 필요한 설정을 먼저 확인하세요.", "Work history or settings associated with AI tools.", "You may lose session continuity or settings needed for recovery.", "Check sessions to resume and settings to preserve.", "text.bubble")
        case "orca-app", "orca", "workspaces", "workspace-history":
            copy = ("Orca의 작업공간이나 이전 작업 자료로 보입니다.", "저장되지 않은 변경이나 다시 열 세션을 잃을 수 있습니다.", "진행 작업·미전송 변경·재개할 세션을 확인하세요.", "Orca workspaces or records of earlier work.", "Unsaved changes or sessions to resume may be lost.", "Check ongoing work, unpublished changes and resumable sessions.", "rectangle.stack")
        case "docker":
            copy = ("컨테이너 이미지·빌드 캐시·서비스 데이터가 섞일 수 있습니다.", "다음 빌드가 느려지거나 서비스 데이터를 잃을 수 있습니다.", "빌드 캐시와 데이터 볼륨을 먼저 구분하세요.", "Container images, build caches and service data may coexist here.", "Cleanup can delay builds or remove service data.", "Separate build caches from data volumes first.", "shippingbox")
        case "other-users":
            copy = ("다른 계정에 속한 자료로 분류했습니다.", "다른 사람의 작업이나 개인 자료에 영향을 줄 수 있습니다.", "소유 계정에서 용도와 보존 여부를 확인하세요.", "Files associated with another user account.", "Changes may affect another person's work or personal files.", "Ask the owning account to review their purpose and retention.", "person.2")
        case "downloads":
            copy = ("내려받은 파일과 설치 자료를 담는 위치입니다.", "같은 내용이어도 필요한 위치나 보관 사본이 다를 수 있습니다.", "사본별 위치와 남길 파일을 비교하세요.", "A location for downloaded files and installers.", "Identical content can still be needed at different locations.", "Compare copies and identify the file to keep.", "arrow.down.circle")
        case "ci":
            copy = ("자동 빌드의 의존성·출력·진단 기록으로 보입니다.", "다음 빌드 지연이나 과거 오류 기록 손실이 생길 수 있습니다.", "작업 상태와 배포·진단에 필요한 파일을 확인하세요.", "Dependencies, outputs and diagnostic records from automated builds.", "Cleanup may delay builds or remove past error records.", "Check job status and files needed for releases or diagnosis.", "hammer")
        case "npm":
            copy = ("JavaScript 패키지의 다운로드 캐시로 분류했습니다.", "다시 설치할 때 인터넷과 같은 패키지 버전이 필요할 수 있습니다.", "반복 사용 여부와 다시 받기 가능한 버전을 확인하세요.", "A download cache for JavaScript packages.", "Reinstallation may require network access and the same versions.", "Check reuse and whether those versions remain available.", "cube.box")
        case "app-cache", "other-cache":
            copy = ("앱이 다시 받거나 만드는 캐시일 수 있습니다.", "다음 실행이 느려지거나 오프라인 작업이 실패할 수 있습니다.", "소유 앱과 반복 사용·재생성 조건을 확인하세요.", "These may be files an app downloads or generates again.", "The next launch may be slower or offline work may fail.", "Check the owning app, reuse and regeneration requirements.", "arrow.triangle.2.circlepath")
        case "evidence":
            copy = ("진단·검증 결과와 실험 자료로 분류했습니다.", "원래 경로를 바꾸면 검색이나 검증 절차가 끊길 수 있습니다.", "보존 기간과 원래 위치를 읽는 도구를 확인하세요.", "Diagnostic records, verification results and experiment files.", "Changing paths may break searches or verification procedures.", "Check retention periods and tools that read the original paths.", "doc.text.magnifyingglass")
        case "models":
            copy = ("로컬 AI 모델의 파일로 보입니다.", "다시 받을 용량이 크거나 같은 버전을 구하지 못할 수 있습니다.", "사용하는 모델 버전과 재다운로드 권한을 확인하세요.", "Files that may contain locally stored AI models.", "Downloads may be large or the same version may be unavailable.", "Check model versions in use and download access.", "square.stack.3d.up")
        case "apps":
            copy = ("설치한 응용 프로그램의 영역입니다.", "앱 기능과 연결된 파일 열기 방식이 달라질 수 있습니다.", "앱의 제거 안내와 필요한 설정을 확인하세요.", "Installed applications and their contents.", "Removal may change app availability and file associations.", "Review the app's uninstall guidance and settings to keep.", "app")
        case "apple-dev", "android":
            copy = ("개발 도구와 가상 기기 자료로 분류했습니다.", "재설치 비용 외에 가상 기기 내부 상태를 잃을 수 있습니다.", "설치 이미지와 기기 안의 사용자 데이터를 구분하세요.", "Development tools and virtual-device files.", "Beyond reinstallation costs, virtual-device state may be lost.", "Distinguish installable images from data inside each device.", "iphone")
        case "git-projects":
            copy = ("Git 프로젝트와 개발 자료로 분류했습니다.", "원격에 없는 변경이나 무시된 파일을 잃을 수 있습니다.", "미전송 커밋·로컬 변경·다른 작업자 사용을 확인하세요.", "Git projects and development files.", "Unpublished changes or ignored files may be lost.", "Check unpublished commits, local changes and other workers.", "curlybraces")
        case "ai-tools", "local-tools":
            copy = ("로컬 도구의 프로그램과 작업 자료가 함께 있을 수 있습니다.", "도구 실행이나 진행 중인 작업에 영향을 줄 수 있습니다.", "설치 파일·설정·일회성 결과를 나누어 확인하세요.", "Local programs and their working files may coexist here.", "Changes may affect tools or ongoing work.", "Separate installed programs, settings and temporary outputs.", "terminal")
        case "documents", "desktop":
            copy = ("직접 보관하거나 작업하는 개인 파일의 위치입니다.", "다른 사본이 없으면 원래 자료를 되찾지 못할 수 있습니다.", "파일을 열어 용도와 독립된 보관본을 확인하세요.", "A location for personal documents and working files.", "Without another copy, the original data may be unrecoverable.", "Open the files and check their purpose and independent copies.", "doc.on.doc")
        case "media":
            copy = ("사진·영상·음악 같은 미디어 자료로 보입니다.", "원본과 편집 프로젝트가 서로 참조할 수 있습니다.", "원본·편집본·라이브러리의 연결을 확인하세요.", "Files that may contain photos, videos or music.", "Originals and editing projects may reference one another.", "Check links between originals, edits and media libraries.", "photo.on.rectangle")
        case "library", "app-support":
            copy = ("앱 설정과 작업 상태를 저장하는 영역으로 보입니다.", "로그인 상태·개인 설정·앱 데이터가 사라질 수 있습니다.", "소유 앱의 저장소 관리 화면에서 확인하세요.", "An area that may store app settings and working state.", "Changes may remove sign-in state, preferences or app data.", "Review storage from the owning app's management screen.", "slider.horizontal.3")
        case "trash":
            copy = ("이미 휴지통에 옮긴 파일이 차지하는 공간입니다.", "비우면 원래 파일로 되돌리기 어려워집니다.", "복원할 파일이 있는지 휴지통에서 살펴보세요.", "Space occupied by files already moved to the Trash.", "Emptying it can make the original files difficult to recover.", "Review the Trash for files you may want to restore.", "trash")
        case "temporary":
            copy = ("임시 위치의 파일이며 실제 사용 여부는 미확인입니다.", "실행 중인 앱이나 빌드가 아직 필요로 할 수 있습니다.", "생성한 작업과 현재 파일 사용을 확인하세요.", "Files in a temporary location; current use is unverified.", "An app or build may still need these files.", "Check which job created them and whether they are in use.", "clock")
        default:
            copy = ("폴더 위치만으로는 사용처를 확인하지 못했습니다.", "용도와 복구 방법을 몰라 변경 영향을 판단할 수 없습니다.", "하위 폴더와 소유 앱부터 확인하세요.", "The location does not establish what these files are used for.", "Their purpose and recovery options are still unknown.", "Start with subfolders and identify the owning application.", "folder")
        }
        purpose = korean ? copy.0 : copy.3
        impact = korean ? copy.1 : copy.4
        if group.reason == .partial {
            next = korean ? "일부 자료를 읽지 못했습니다. 누락 범위를 먼저 확인하세요." : "Some files could not be inspected. Review the missing scope first."
        } else if group.decision == .protect {
            next = korean ? "보호 중입니다. " + copy.2 : "Protected. " + copy.5
        } else {
            next = korean ? copy.2 : copy.5
        }
        symbol = copy.6
    }
}

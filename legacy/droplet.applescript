-- 넘버스 교과서 메이커: PDF를 앱 아이콘에 끌어다 놓거나, 앱을 열어 PDF를 고릅니다.
property appTitle : "넘버스 교과서 메이커"

on run
	try
		set picked to choose file with prompt "Numbers 교과서로 만들 PDF를 고르세요." of type {"com.adobe.pdf"} with multiple selections allowed
	on error number -128
		return
	end try
	makeBooks(picked)
end run

on open droppedItems
	makeBooks(droppedItems)
end open

on makeBooks(theFiles)
	set pdfPaths to {}
	repeat with f in theFiles
		set p to POSIX path of f
		if p ends with ".pdf" or p ends with ".PDF" then set end of pdfPaths to p
	end repeat
	if pdfPaths is {} then
		display dialog "PDF 파일만 넣을 수 있습니다." with title appTitle buttons {"확인"} default button 1 with icon caution
		return
	end if
	set engine to POSIX path of (path to resource "ntb")
	set args to {}

	-- 1) 시트 나누기
	set c1 to "목차(책갈피)대로: 단원마다 시트"
	set c2 to "목차 둘째 단계까지: 차시마다 시트"
	set c3 to "몇 쪽씩 나누기"
	set c4 to "쪽 범위 직접 쓰기"
	set c5 to "한 시트에 모두"
	set pick to choose from list {c1, c2, c3, c4, c5} with title appTitle with prompt "시트를 어떻게 나눌까요?" & return & "(목차가 없는 PDF는 8쪽씩 나눕니다)" default items {c1}
	if pick is false then return
	set pick to item 1 of pick
	if pick is c1 then
		set args to args & {"--split", "toc"}
	else if pick is c2 then
		set args to args & {"--split", "toc:2"}
	else if pick is c3 then
		set n to askNumber("한 시트에 몇 쪽씩 넣을까요?", "8")
		if n is missing value then return
		set args to args & {"--split", "every:" & n}
	else if pick is c4 then
		if (count of pdfPaths) > 1 then
			display dialog "쪽 범위는 PDF를 하나씩 넣을 때만 쓸 수 있습니다." with title appTitle buttons {"확인"} default button 1 with icon caution
			return
		end if
		try
			set r to text returned of (display dialog "PDF 쪽 번호로, 한 줄에 시트 하나씩 쓰세요." & return & "예) 3-12 1단원 물질의 상태" with title appTitle default answer "3-12 1단원" & return & "13-22 2단원" buttons {"취소", "다음"} default button 2 cancel button 1)
		on error number -128
			return
		end try
		set args to args & {"--split", "ranges", "--ranges", r}
	else
		set args to args & {"--split", "one"}
	end if

	-- 2) 배치
	set l1 to "책처럼 두 쪽씩 펼치기(홀수 쪽이 오른쪽)"
	set l2 to "한 쪽씩 나란히"
	set pick2 to choose from list {l1, l2} with title appTitle with prompt "쪽을 어떻게 놓을까요?" default items {l1}
	if pick2 is false then return
	if item 1 of pick2 is l2 then
		set perRow to askNumber("한 줄에 몇 쪽씩 놓을까요?", "6")
		if perRow is missing value then return
		set args to args & {"--layout", "grid", "--per-row", perRow}
	else
		set perRow to askNumber("한 줄에 펼침면을 몇 개씩 놓을까요?", "4")
		if perRow is missing value then return
		set args to args & {"--layout", "spread", "--per-row", perRow}
	end if

	-- 3) 만들기
	set cmd to quoted form of engine & " make --print-paths"
	repeat with p in pdfPaths
		set cmd to cmd & " " & quoted form of (p as text)
	end repeat
	repeat with a in args
		set cmd to cmd & " " & quoted form of (a as text)
	end repeat
	set progress description to "Numbers 교과서를 만드는 중입니다."
	set progress additional description to "PDF " & (count of pdfPaths) & "개. 쪽이 많으면 몇 분 걸립니다. Numbers 창은 건드리지 마세요."
	set progress total steps to -1
	set logPath to POSIX path of (path to temporary items) & "ntb-last.log"
	try
		set out to do shell script cmd & " 2>" & quoted form of logPath
	on error
		set errText to do shell script "tail -n 6 " & quoted form of logPath
		display dialog "만들지 못했습니다." & return & return & errText with title appTitle buttons {"확인"} default button 1 with icon stop
		return
	end try

	set made to {}
	set msg to ""
	repeat with ln in paragraphs of out
		set ln to ln as text
		if ln is not "" then
			set AppleScript's text item delimiters to tab
			set parts to text items of ln
			set AppleScript's text item delimiters to ""
			set end of made to item 1 of parts
			set msg to msg & "• " & lastName(item 1 of parts) & return & "   " & item 2 of parts & ", 시트 " & item 3 of parts & "개, " & item 4 of parts & return
		end if
	end repeat
	set b to button returned of (display dialog "완성했습니다." & return & return & msg with title appTitle buttons {"닫기", "Finder에서 보기"} default button 2)
	if b is "Finder에서 보기" then
		do shell script "open -R " & quoted form of (item 1 of made)
	end if
end makeBooks

on askNumber(promptText, defaultValue)
	repeat
		try
			set t to text returned of (display dialog promptText with title appTitle default answer defaultValue buttons {"취소", "다음"} default button 2 cancel button 1)
		on error number -128
			return missing value
		end try
		try
			set n to t as integer
			if n ≥ 1 and n ≤ 50 then return n as text
		end try
		display dialog "1부터 50 사이 숫자로 써 주세요." with title appTitle buttons {"확인"} default button 1
	end repeat
end askNumber

on lastName(p)
	set AppleScript's text item delimiters to "/"
	set n to last text item of p
	set AppleScript's text item delimiters to ""
	return n
end lastName

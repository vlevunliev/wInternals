; stubs.asm - MSVC x64 RTL compatibility stubs
; Compile: nasm -f win64 stubs.asm -o stubs.obj
;
; Contains:
;   __chkstk          - stack page probe (required for large stack frames)
;   __security_cookie - GS cookie data symbol (must be a real data symbol)

bits 64

; ============================================================
; DATA SECTION - Security cookie
; ============================================================
section .data

global __security_cookie
__security_cookie:
    dq  0BB40E64E2B9A0375h    ; MSVC default sentinel value


; ============================================================
; CODE SECTION
; ============================================================
section .text

; __chkstk
;
; Called by MSVC-compiled functions that allocate more than one
; page (4096 bytes) on the stack. Probes each page downward so
; the OS can commit the stack pages before they are used.
;
; Input:  RAX = number of bytes to allocate
; Output: RAX preserved (caller uses it for SUB RSP, RAX)
; Clobbers: nothing (RCX used internally, saved/restored)
;
global __chkstk
__chkstk:
    push    rcx
    push    rax

    ; After two pushes: RSP is 24 bytes below original caller RSP
    ;   [rsp+0]  = saved rax
    ;   [rsp+8]  = saved rcx
    ;   [rsp+16] = return address
    ;   rsp+24   = caller RSP before CALL __chkstk
    lea     rcx, [rsp + 24]     ; rcx = caller RSP (probe start, going down)

    cmp     rax, 4096
    jb      .small              ; allocation < 1 page, probe just the tail

.loop:
    sub     rcx, 4096
    test    dword [rcx], ecx    ; read probe (commits the page), ecx is scratch-safe
    sub     rax, 4096
    cmp     rax, 4096
    ja      .loop

.small:
    sub     rcx, rax
    test    dword [rcx], ecx    ; probe the final (partial) page

    pop     rax
    pop     rcx
    ret

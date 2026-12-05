package main

import "unsafe"
import "C"

func unsafe_(p *C.char) unsafe.Pointer { return unsafe.Pointer(p) }

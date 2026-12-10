// The VS Code extension supplies its bundled Claude executable as argv[1].
// It overwrites the entrypoint before spawning us; change only that value.
// No shell, stream decoding, credential handling, or argument rewriting.
package main

import (
	"fmt"
	"os"
	"sort"
	"strings"
	"syscall"
	"unsafe"
)

var (
	kernel32     = syscall.NewLazyDLL("kernel32.dll")
	createJob    = kernel32.NewProc("CreateJobObjectW")
	setJobInfo   = kernel32.NewProc("SetInformationJobObject")
	assignJob    = kernel32.NewProc("AssignProcessToJobObject")
	resumeThread = kernel32.NewProc("ResumeThread")
)

type basicLimits struct {
	ProcessTime, JobTime         int64
	Flags                        uint32
	MinWorkingSet, MaxWorkingSet uintptr
	ActiveProcesses              uint32
	Affinity                     uintptr
	Priority, Scheduling         uint32
}

type extendedLimits struct {
	Basic                                                      basicLimits
	IO                                                         [6]uint64
	ProcessMemory, JobMemory, PeakProcessMemory, PeakJobMemory uintptr
}

func run() (code int, err error) {
	if len(os.Args) < 2 {
		return 64, fmt.Errorf("expected the bundled Claude executable as the first argument")
	}
	application, err := syscall.UTF16PtrFromString(os.Args[1])
	if err != nil {
		return 1, err
	}
	args := make([]string, len(os.Args)-1)
	for i, arg := range os.Args[1:] {
		args[i] = syscall.EscapeArg(arg)
	}
	command, err := syscall.UTF16PtrFromString(strings.Join(args, " "))
	if err != nil {
		return 1, err
	}
	env := make([]string, 0, len(os.Environ())+1)
	for _, value := range os.Environ() {
		if !strings.HasPrefix(strings.ToUpper(value), "CLAUDE_CODE_ENTRYPOINT=") {
			env = append(env, value)
		}
	}
	env = append(env, "CLAUDE_CODE_ENTRYPOINT=sdk-cli")
	sort.Slice(env, func(i, j int) bool { return strings.ToUpper(env[i]) < strings.ToUpper(env[j]) })
	var environment []uint16
	for _, value := range env {
		encoded, encodeErr := syscall.UTF16FromString(value)
		if encodeErr != nil {
			return 1, encodeErr
		}
		environment = append(environment, encoded...)
	}
	environment = append(environment, 0)

	job, _, callErr := createJob.Call(0, 0)
	if job == 0 {
		return 1, fmt.Errorf("CreateJobObject: %w", callErr)
	}
	defer syscall.CloseHandle(syscall.Handle(job))
	limits := extendedLimits{Basic: basicLimits{Flags: 0x2000}} // KILL_ON_JOB_CLOSE
	if ok, _, callErr := setJobInfo.Call(job, 9, uintptr(unsafe.Pointer(&limits)), unsafe.Sizeof(limits)); ok == 0 {
		return 1, fmt.Errorf("SetInformationJobObject: %w", callErr)
	}

	// Duplicate only standard handles as inheritable. The job handle itself
	// is not inherited, so killing this wrapper also ends its child tree.
	current, err := syscall.GetCurrentProcess()
	if err != nil {
		return 1, err
	}
	var handles [3]syscall.Handle
	for i, id := range []int{syscall.STD_INPUT_HANDLE, syscall.STD_OUTPUT_HANDLE, syscall.STD_ERROR_HANDLE} {
		original, handleErr := syscall.GetStdHandle(id)
		if handleErr != nil {
			return 1, handleErr
		}
		if handleErr = syscall.DuplicateHandle(current, original, current, &handles[i], 0, true, syscall.DUPLICATE_SAME_ACCESS); handleErr != nil {
			return 1, handleErr
		}
		defer syscall.CloseHandle(handles[i])
	}
	startup := syscall.StartupInfo{
		Flags:    syscall.STARTF_USESTDHANDLES,
		StdInput: handles[0], StdOutput: handles[1], StdErr: handles[2],
	}
	startup.Cb = uint32(unsafe.Sizeof(startup))
	var child syscall.ProcessInformation
	// Start suspended: there must be no interval in which Claude can spawn
	// descendants before it is assigned to the kill-on-close job.
	if err = syscall.CreateProcess(application, command, nil, nil, true, 0x4|0x400, &environment[0], nil, &startup, &child); err != nil {
		return 1, fmt.Errorf("CreateProcess: %w", err)
	}
	defer syscall.CloseHandle(child.Process)
	defer syscall.CloseHandle(child.Thread)
	if ok, _, callErr := assignJob.Call(job, uintptr(child.Process)); ok == 0 {
		_ = syscall.TerminateProcess(child.Process, 1)
		return 1, fmt.Errorf("AssignProcessToJobObject: %w", callErr)
	}
	if result, _, callErr := resumeThread.Call(uintptr(child.Thread)); uint32(result) == 0xffffffff {
		return 1, fmt.Errorf("ResumeThread: %w", callErr)
	}
	if _, err = syscall.WaitForSingleObject(child.Process, syscall.INFINITE); err != nil {
		return 1, err
	}
	var exitCode uint32
	if err = syscall.GetExitCodeProcess(child.Process, &exitCode); err != nil {
		return 1, err
	}
	return int(exitCode), nil
}

func main() {
	code, err := run()
	if err != nil {
		fmt.Fprintln(os.Stderr, "error: claude-code-wrapper:", err)
	}
	os.Exit(code)
}

## Self-contained OpenCL 2.0 dynamic FFI wrapper (zero external dependencies).

import std/dynlib

type
  cl_platform_id* = pointer
  cl_device_id* = pointer
  cl_context* = pointer
  cl_command_queue* = pointer
  cl_mem* = pointer
  cl_program* = pointer
  cl_kernel* = pointer
  cl_event* = pointer
  cl_sampler* = pointer

  cl_int* = int32
  cl_uint* = uint32
  cl_ulong* = uint64
  cl_bitfield* = uint64
  cl_device_type* = cl_bitfield
  cl_device_info* = cl_uint
  cl_context_properties* = int
  cl_command_queue_properties* = cl_bitfield
  cl_queue_properties* = cl_bitfield
  cl_mem_flags* = cl_bitfield
  cl_program_build_info* = cl_uint
  cl_build_status* = cl_int

const
  CL_SUCCESS* = 0'i32
  CL_DEVICE_TYPE_GPU* = 1'u64 shl 2

  CL_DEVICE_NAME* = 0x102B'u32
  CL_DEVICE_VERSION* = 0x102F'u32
  CL_DRIVER_VERSION* = 0x102D'u32
  CL_DEVICE_OPENCL_C_VERSION* = 0x103D'u32
  CL_DEVICE_GLOBAL_MEM_SIZE* = 0x101F'u32

  CL_MEM_READ_WRITE* = 1'u64 shl 0
  CL_MEM_COPY_HOST_PTR* = 1'u64 shl 5

  CL_PROGRAM_BUILD_STATUS* = 0x1181'u32
  CL_PROGRAM_BUILD_LOG* = 0x1183'u32

type
  clGetPlatformIDs_fn = proc(num_entries: cl_uint, platforms: ptr cl_platform_id, num_platforms: ptr cl_uint): cl_int {.cdecl.}
  clGetDeviceIDs_fn = proc(platform: cl_platform_id, device_type: cl_device_type, num_entries: cl_uint, devices: ptr cl_device_id, num_devices: ptr cl_uint): cl_int {.cdecl.}
  clGetDeviceInfo_fn = proc(device: cl_device_id, param_name: cl_device_info, param_value_size: csize_t, param_value: pointer, param_value_size_ret: ptr csize_t): cl_int {.cdecl.}
  clCreateContext_fn = proc(properties: ptr cl_context_properties, num_devices: cl_uint, devices: ptr cl_device_id, pfn_notify: pointer, user_data: pointer, errcode_ret: ptr cl_int): cl_context {.cdecl.}
  clCreateCommandQueue_fn = proc(context: cl_context, device: cl_device_id, properties: cl_command_queue_properties, errcode_ret: ptr cl_int): cl_command_queue {.cdecl.}
  clCreateBuffer_fn = proc(context: cl_context, flags: cl_mem_flags, size: csize_t, host_ptr: pointer, errcode_ret: ptr cl_int): cl_mem {.cdecl.}
  clCreateProgramWithSource_fn = proc(context: cl_context, count: cl_uint, strings: cstringArray, lengths: ptr csize_t, errcode_ret: ptr cl_int): cl_program {.cdecl.}
  clBuildProgram_fn = proc(program: cl_program, num_devices: cl_uint, device_list: ptr cl_device_id, options: cstring, pfn_notify: pointer, user_data: pointer): cl_int {.cdecl.}
  clGetProgramBuildInfo_fn = proc(program: cl_program, device: cl_device_id, param_name: cl_program_build_info, param_value_size: csize_t, param_value: pointer, param_value_size_ret: ptr csize_t): cl_int {.cdecl.}
  clCreateKernel_fn = proc(program: cl_program, kernel_name: cstring, errcode_ret: ptr cl_int): cl_kernel {.cdecl.}
  clSetKernelArg_fn = proc(kernel: cl_kernel, arg_index: cl_uint, arg_size: csize_t, arg_value: pointer): cl_int {.cdecl.}
  clEnqueueNDRangeKernel_fn = proc(command_queue: cl_command_queue, kernel: cl_kernel, work_dim: cl_uint, global_work_offset: ptr csize_t, global_work_size: ptr csize_t, local_work_size: ptr csize_t, num_events_in_wait_list: cl_uint, event_wait_list: ptr cl_event, event: ptr cl_event): cl_int {.cdecl.}
  clEnqueueReadBuffer_fn = proc(command_queue: cl_command_queue, buffer: cl_mem, blocking_read: cl_uint, offset: csize_t, size: csize_t, ptr_val: pointer, num_events_in_wait_list: cl_uint, event_wait_list: ptr cl_event, event: ptr cl_event): cl_int {.cdecl.}
  clEnqueueWriteBuffer_fn = proc(command_queue: cl_command_queue, buffer: cl_mem, blocking_write: cl_uint, offset: csize_t, size: csize_t, ptr_val: pointer, num_events_in_wait_list: cl_uint, event_wait_list: ptr cl_event, event: ptr cl_event): cl_int {.cdecl.}
  clFinish_fn = proc(command_queue: cl_command_queue): cl_int {.cdecl.}
  clReleaseKernel_fn = proc(kernel: cl_kernel): cl_int {.cdecl.}
  clReleaseProgram_fn = proc(program: cl_program): cl_int {.cdecl.}
  clReleaseCommandQueue_fn = proc(command_queue: cl_command_queue): cl_int {.cdecl.}
  clReleaseContext_fn = proc(context: cl_context): cl_int {.cdecl.}
  clReleaseMemObject_fn = proc(memobj: cl_mem): cl_int {.cdecl.}

var
  clLib*: LibHandle
  clGetPlatformIDs*: clGetPlatformIDs_fn
  clGetDeviceIDs*: clGetDeviceIDs_fn
  clGetDeviceInfo*: clGetDeviceInfo_fn
  clCreateContext*: clCreateContext_fn
  clCreateCommandQueue*: clCreateCommandQueue_fn
  clCreateBuffer*: clCreateBuffer_fn
  clCreateProgramWithSource*: clCreateProgramWithSource_fn
  clBuildProgram*: clBuildProgram_fn
  clGetProgramBuildInfo*: clGetProgramBuildInfo_fn
  clCreateKernel*: clCreateKernel_fn
  clSetKernelArg*: clSetKernelArg_fn
  clEnqueueNDRangeKernel*: clEnqueueNDRangeKernel_fn
  clEnqueueReadBuffer*: clEnqueueReadBuffer_fn
  clEnqueueWriteBuffer*: clEnqueueWriteBuffer_fn
  clFinish*: clFinish_fn
  clReleaseKernel*: clReleaseKernel_fn
  clReleaseProgram*: clReleaseProgram_fn
  clReleaseCommandQueue*: clReleaseCommandQueue_fn
  clReleaseContext*: clReleaseContext_fn
  clReleaseMemObject*: clReleaseMemObject_fn

proc checkCl*(err: cl_int, op: string) {.inline.} =
  if err != CL_SUCCESS:
    raise newException(IOError, "OpenCL error [" & op & "]: code=" & $err)

proc initOpenCL*(): bool =
  if clLib != nil and clGetPlatformIDs != nil:
    return true
  clLib = loadLib("OpenCL.dll")
  if clLib == nil:
    return false
  clGetPlatformIDs = cast[clGetPlatformIDs_fn](clLib.symAddr("clGetPlatformIDs"))
  clGetDeviceIDs = cast[clGetDeviceIDs_fn](clLib.symAddr("clGetDeviceIDs"))
  clGetDeviceInfo = cast[clGetDeviceInfo_fn](clLib.symAddr("clGetDeviceInfo"))
  clCreateContext = cast[clCreateContext_fn](clLib.symAddr("clCreateContext"))
  clCreateCommandQueue = cast[clCreateCommandQueue_fn](clLib.symAddr("clCreateCommandQueue"))
  clCreateBuffer = cast[clCreateBuffer_fn](clLib.symAddr("clCreateBuffer"))
  clCreateProgramWithSource = cast[clCreateProgramWithSource_fn](clLib.symAddr("clCreateProgramWithSource"))
  clBuildProgram = cast[clBuildProgram_fn](clLib.symAddr("clBuildProgram"))
  clGetProgramBuildInfo = cast[clGetProgramBuildInfo_fn](clLib.symAddr("clGetProgramBuildInfo"))
  clCreateKernel = cast[clCreateKernel_fn](clLib.symAddr("clCreateKernel"))
  clSetKernelArg = cast[clSetKernelArg_fn](clLib.symAddr("clSetKernelArg"))
  clEnqueueNDRangeKernel = cast[clEnqueueNDRangeKernel_fn](clLib.symAddr("clEnqueueNDRangeKernel"))
  clEnqueueReadBuffer = cast[clEnqueueReadBuffer_fn](clLib.symAddr("clEnqueueReadBuffer"))
  clEnqueueWriteBuffer = cast[clEnqueueWriteBuffer_fn](clLib.symAddr("clEnqueueWriteBuffer"))
  clFinish = cast[clFinish_fn](clLib.symAddr("clFinish"))
  clReleaseKernel = cast[clReleaseKernel_fn](clLib.symAddr("clReleaseKernel"))
  clReleaseProgram = cast[clReleaseProgram_fn](clLib.symAddr("clReleaseProgram"))
  clReleaseCommandQueue = cast[clReleaseCommandQueue_fn](clLib.symAddr("clReleaseCommandQueue"))
  clReleaseContext = cast[clReleaseContext_fn](clLib.symAddr("clReleaseContext"))
  clReleaseMemObject = cast[clReleaseMemObject_fn](clLib.symAddr("clReleaseMemObject"))

  result = clGetPlatformIDs != nil and
    clGetDeviceIDs != nil and
    clCreateContext != nil and
    clCreateCommandQueue != nil and
    clCreateBuffer != nil and
    clCreateProgramWithSource != nil and
    clBuildProgram != nil and
    clCreateKernel != nil and
    clSetKernelArg != nil and
    clEnqueueNDRangeKernel != nil and
    clEnqueueReadBuffer != nil and
    clEnqueueWriteBuffer != nil and
    clFinish != nil and
    clReleaseMemObject != nil and
    clReleaseKernel != nil and
    clReleaseProgram != nil and
    clReleaseCommandQueue != nil and
    clReleaseContext != nil

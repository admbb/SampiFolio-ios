#define PY_SSIZE_T_CLEAN
#include <Python.h>
#import "SFPythonBridge.h"

namespace {
PyThreadState *saved = nullptr;
PyObject *runner = nullptr;

NSString *failure(NSString *message) {
    NSData *data = [NSJSONSerialization dataWithJSONObject:@{@"stderr": message ?: @"Python 执行失败",
        @"stdout": @"", @"svgs": @[], @"latex": @""} options:0 error:nullptr];
    return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
}

NSString *pythonError() {
    PyObject *exc = PyErr_GetRaisedException();
    PyObject *message = exc ? PyObject_Str(exc) : nullptr;
    const char *text = message ? PyUnicode_AsUTF8(message) : nullptr;
    NSString *result = failure(text ? [NSString stringWithUTF8String:text] : @"Python 初始化失败");
    Py_XDECREF(message);
    Py_XDECREF(exc);
    PyErr_Clear();
    return result;
}

NSString *initializePython() {
    NSString *root = NSBundle.mainBundle.resourcePath;
    NSString *cache = [NSTemporaryDirectory() stringByAppendingPathComponent:@"sf-mpl"];
    setenv("MPLCONFIGDIR", cache.fileSystemRepresentation, 1);
    PyPreConfig pre;
    PyPreConfig_InitIsolatedConfig(&pre);
    pre.utf8_mode = 1;
    PyStatus status = Py_PreInitialize(&pre);
    if (PyStatus_Exception(status)) return failure(@"Python UTF-8 配置失败");

    PyConfig config;
    PyConfig_InitIsolatedConfig(&config);
    config.buffered_stdio = 0;
    config.write_bytecode = 0;
    config.install_signal_handlers = 0;
    config.site_import = 0;
    config.module_search_paths_set = 1;
    NSString *lib = [NSString stringWithFormat:@"python/lib/python%d.%d", PY_MAJOR_VERSION, PY_MINOR_VERSION];
    status = PyConfig_SetBytesString(&config, &config.home,
        [root stringByAppendingPathComponent:@"python"].fileSystemRepresentation);
    for (NSString *part in @[lib, [lib stringByAppendingPathComponent:@"lib-dynload"], @"python_app", @"app_packages"]) {
        if (PyStatus_Exception(status)) break;
        wchar_t *path = Py_DecodeLocale([root stringByAppendingPathComponent:part].fileSystemRepresentation, nullptr);
        if (!path) {
            PyConfig_Clear(&config);
            return failure(@"Python 路径无效");
        }
        status = PyWideStringList_Append(&config.module_search_paths, path);
        PyMem_RawFree(path);
    }
    if (!PyStatus_Exception(status)) status = Py_InitializeFromConfig(&config);
    PyConfig_Clear(&config);
    if (PyStatus_Exception(status))
        return failure(status.err_msg ? [NSString stringWithUTF8String:status.err_msg] : @"Python 初始化失败");
    PyObject *module = PyImport_ImportModule("sf_runner");
    runner = module ? PyObject_GetAttrString(module, "run") : nullptr;
    Py_XDECREF(module);
    NSString *error = runner ? nil : pythonError();
    saved = PyEval_SaveThread();
    return error;
}

NSString *execute(NSString *source, NSString *session, BOOL reset) {
    static dispatch_once_t once;
    static NSString *startupError;
    dispatch_once(&once, ^{ startupError = initializePython(); });
    if (startupError) return startupError;
    PyEval_RestoreThread(saved);
    PyObject *value = PyObject_CallFunction(runner, "s#si", source.UTF8String,
        (Py_ssize_t)[source lengthOfBytesUsingEncoding:NSUTF8StringEncoding], session.UTF8String, (int)reset);
    const char *json = value ? PyUnicode_AsUTF8(value) : nullptr;
    NSString *result = json ? [NSString stringWithUTF8String:json] : pythonError();
    Py_XDECREF(value);
    saved = PyEval_SaveThread();
    return result;
}
}

void SFRunPython(NSString *source, NSString *session, BOOL reset, void (^completion)(NSString *)) {
    // GCD serial queues can migrate between OS threads. Keep one native thread
    // for CPython's saved thread state, import locks and extension TLS.
    static NSCondition *condition;
    static NSMutableArray *pending;
    static NSThread *worker;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        condition = [NSCondition new];
        pending = [NSMutableArray array];
        worker = [[NSThread alloc] initWithBlock:^{
            while (true) {
                @autoreleasepool {
                    [condition lock];
                    while (pending.count == 0) [condition wait];
                    dispatch_block_t next = (dispatch_block_t)pending.firstObject;
                    [pending removeObjectAtIndex:0];
                    [condition unlock];
                    next();
                }
            }
        }];
        worker.name = @"com.sampifolio.python.serial";
        worker.stackSize = 8 * 1024 * 1024;
        worker.qualityOfService = NSQualityOfServiceUserInitiated;
        [worker start];
    });
    dispatch_block_t task = ^{
        NSString *result = execute(source, session, reset);
        dispatch_async(dispatch_get_main_queue(), ^{ completion(result); });
    };
    [condition lock];
    [pending addObject:[task copy]];
    [condition signal];
    [condition unlock];
}

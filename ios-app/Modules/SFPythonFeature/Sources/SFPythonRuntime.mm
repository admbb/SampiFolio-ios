#define PY_SSIZE_T_CLEAN
#include <Python.h>
#include <time.h>
#import "SFPythonBridge.h"

@implementation SFPythonCancellation
@end

namespace {
PyThreadState *saved = nullptr;
PyObject *runner = nullptr;
// Only the dedicated interpreter thread installs and reads the active token.
SFPythonCancellation *activeToken = nil;

PyObject *checkedClock(PyObject *, PyObject *) {
    if (activeToken.isCancelled) {
        PyErr_SetString(PyExc_InterruptedError, "Execution cancelled");
        return nullptr;
    }
    struct timespec now;
    if (clock_gettime(CLOCK_MONOTONIC, &now) != 0) return PyErr_SetFromErrno(PyExc_OSError);
    return PyFloat_FromDouble(now.tv_sec + now.tv_nsec * 1e-9);
}

// Scope the clock to sf_runner's existing cooperative checkpoints. Never
// interrupt a native extension or change time.monotonic for other modules.
static const char *installGuards = R"PY(
import ast
import io
from types import SimpleNamespace
import sf_runner as runner

runner.time = SimpleNamespace(monotonic=checked_clock)

class ByteOutput(io.StringIO):
    remaining = 32768

    def write(self, text):
        data = text.encode("utf-8", "replace")
        if len(data) > self.remaining:
            super().write(data[:self.remaining].decode("utf-8", "ignore"))
            self.remaining = 0
            raise ValueError("输出超过 32 KB，已截断")
        self.remaining -= len(data)
        return super().write(data.decode("utf-8"))

runner._Output = ByteOutput
original_check = runner._check

def checked_source(source):
    tree, modules = original_check(source)
    # Do not let the notebook persist capabilities or rebind callable names.
    calls = {n.func for n in ast.walk(tree) if isinstance(n, ast.Call)}
    bases = {n.value for n in ast.walk(tree) if isinstance(n, ast.Attribute)}
    for node in ast.walk(tree):
        if isinstance(node, ast.Name):
            if node.id in runner._MODULES and node not in bases:
                raise PermissionError("不允许直接引用模块")
            if node.id in ("sum", "len", "round", "abs", "print", "parse_latex", "plot_expr") and node not in calls:
                raise PermissionError("内置函数仅允许直接调用")
        if isinstance(node, ast.Attribute) and node not in calls and node.attr not in ("pi", "E", "oo"):
            raise PermissionError("数学与绘图函数仅允许直接调用")
    return tree, modules

runner._check = checked_source

# Bound precision before SymPy enters a potentially long native allocation.
original_math = runner._math

def checked_math(fn):
    call = original_math(fn)
    if fn.__name__ != "N":
        return call

    def numeric(*args, **kwargs):
        if len(args) >= 2 and (type(args[1]) is not int or not 1 <= args[1] <= 4096):
            raise ValueError("数值精度应在 1–4096 位之间")
        return call(*args, **kwargs)
    return numeric

runner._math = checked_math
)PY";

bool configureRunner() {
    static PyMethodDef clockMethod = {"checked_clock", checkedClock, METH_NOARGS, nullptr};
    PyObject *scope = PyDict_New();
    PyObject *clock = scope ? PyCFunction_New(&clockMethod, nullptr) : nullptr;
    PyObject *installed = nullptr;
    if (scope && clock && PyDict_SetItemString(scope, "checked_clock", clock) == 0) {
        installed = PyRun_String(installGuards, Py_file_input, scope, scope);
    }
    Py_XDECREF(clock);
    Py_XDECREF(scope);
    if (!installed) return false;
    Py_DECREF(installed);
    return true;
}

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
    runner = module && configureRunner() ? PyObject_GetAttrString(module, "run") : nullptr;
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
    PyObject *value = PyObject_CallFunction(runner, "s#s#i", source.UTF8String,
        (Py_ssize_t)[source lengthOfBytesUsingEncoding:NSUTF8StringEncoding], session.UTF8String,
        (Py_ssize_t)[session lengthOfBytesUsingEncoding:NSUTF8StringEncoding], (int)reset);
    Py_ssize_t length = 0;
    const char *json = value ? PyUnicode_AsUTF8AndSize(value, &length) : nullptr;
    NSString *result = json ? [[NSString alloc] initWithBytes:json length:(NSUInteger)length encoding:NSUTF8StringEncoding] : pythonError();
    Py_XDECREF(value);
    saved = PyEval_SaveThread();
    return result;
}
}

void SFRunPython(NSString *source, NSString *session, BOOL reset, void (^completion)(NSString *)) {
    SFRunPythonCancellable(source, session, reset, nil, completion);
}

void SFRunPythonCancellable(NSString *source, NSString *session, BOOL reset,
                            SFPythonCancellation *cancellation, void (^completion)(NSString *)) {
    if (!reset && (source.length > 16384 || [source lengthOfBytesUsingEncoding:NSUTF8StringEncoding] > 16384)) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!cancellation.isCancelled) {
                completion(@"{\"stderr\":\"源码超过 16 KB 上限，请精简后重试\",\"stdout\":\"\",\"latex\":\"\",\"svgs\":[]}");
            }
        });
        return;
    }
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
    NSString *code = [source copy];
    NSString *sessionID = [session copy];
    dispatch_block_t task = ^{
        if (cancellation.isCancelled) return;
        activeToken = cancellation;
        NSString *result = execute(code, sessionID, reset);
        activeToken = nil;
        if (!cancellation.isCancelled) {
            dispatch_async(dispatch_get_main_queue(), ^{
                if (!cancellation.isCancelled) completion(result);
            });
        }
    };
    [condition lock];
    // Always accept cleanup, even when many windows submit work concurrently.
    if (!reset && pending.count >= 32) {
        [condition unlock];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!cancellation.isCancelled) {
                completion(@"{\"stderr\":\"演算队列已满，请稍后重试\",\"stdout\":\"\",\"latex\":\"\",\"svgs\":[]}");
            }
        });
        return;
    }
    [pending addObject:[task copy]];
    [condition signal];
    [condition unlock];
}

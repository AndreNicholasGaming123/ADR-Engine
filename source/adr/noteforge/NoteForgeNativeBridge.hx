package adr.noteforge;

import haxe.io.Bytes;

#if cpp
@:build(adr.noteforge.NoteForgeNativeMacro.build())
@:cppFileCode('
#include <cstdio>
#include <cstring>
#include <mutex>
#include "noteforge_lzma_glue.h"
#include "zstd.h"

static std::mutex natFileLock;
static FILE *natFiles[1024];

static int natFileOpen(::String path, int mode)
{
	FILE *f = 0;
#ifdef _WIN32
	const wchar_t *m = mode == 0 ? L"rb" : (mode == 1 ? L"wb" : L"r+b");
	hx::strbuf buf;
	const wchar_t *name = path.wchar_str(&buf);
	hx::EnterGCFreeZone();
	f = _wfopen(name, m);
	hx::ExitGCFreeZone();
#else
	const char *m = mode == 0 ? "rb" : (mode == 1 ? "wb" : "r+b");
	hx::strbuf buf;
	const char *name = path.utf8_str(&buf);
	hx::EnterGCFreeZone();
	f = fopen(name, m);
	hx::ExitGCFreeZone();
#endif
	if (!f) return -1;
	std::lock_guard<std::mutex> lock(natFileLock);
	for (int i = 0; i < 1024; i++)
	{
		if(!natFiles[i])
		{
			natFiles[i] = f;
			return i;
		}
	}
	fclose(f);
	return -2;
}

static FILE *natFileOf(int id)
{
	if (id < 0 || id >= 1024) return 0;
	std::lock_guard<std::mutex> lock(natFileLock);
	return natFiles[id];
}

static void natFileClose(int id)
{
	FILE *f = 0;
	{
		std::lock_guard<std::mutex> lock(natFileLock);
		if(id < 0 || id >= 1024) return;
		f = natFiles[id];
		natFiles[id] = 0;
	}
	if (f)
	{
		hx::EnterGCFreeZone();
		fclose(f);
		hx::ExitGCFreeZone();
	}
}

static int natFileRead(int id, Array<unsigned char> data, int pos, int len)
{
	FILE *f = natFileOf(id);
	if(!f || len <= 0) return 0;
	unsigned char * volatile pin = (unsigned char *)data->getBase();
	unsigned char *p = (unsigned char *)pin + pos;
	hx::EnterGCFreeZone();
	size_t got = fread(p, 1, (size_t)len, f);
	hx::ExitGCFreeZone();
	return (int)got;
}

static int natFileWrite(int id, Array<unsigned char> data, int pos, int len)
{
	FILE *f = natFileOf(id);
	if(!f || len <= 0) return 0;
	unsigned char * volatile pin = (unsigned char *)data->getBase();
	unsigned char *p = (unsigned char *)pin + pos;
	hx::EnterGCFreeZone();
	size_t put = fwrite(p, 1, (size_t)len, f);
	hx::ExitGCFreeZone();
	return (int)put;
}

static bool natFileSeek(int id, double offset, int whence)
{
	FILE *f = natFileOf(id);
	if (!f) return false;
	int w = whence == 2 ? SEEK_END : SEEK_SET;
#ifdef _WIN32
	return _fseeki64(f, (long long)offset, w) == 0;
#else
	return fseeko(f, (off_t)offset, w) == 0;
#endif
}

static double natFileTell(int id)
{
	FILE *f = natFileOf(id);
	if (!f) return -1;
#ifdef _WIN32
	return (double)_ftelli64(f);
#else
	return (double)ftello(f);
#endif
}

static bool natFileFlush(int id)
{
	FILE *f = natFileOf(id);
	if (!f) return false;
	hx::EnterGCFreeZone();
	int r = fflush(f);
	hx::ExitGCFreeZone();
	return r == 0;
}

static int natLzmaEncode(Array<unsigned char> src, int srcPos, int srcLen, Array<unsigned char> dst, int dstPos, int dstRoom, Array<unsigned char> props, int level, int dict, int lc, int lp, int pb)
{
	unsigned char * volatile pinSrc = (unsigned char *)src->getBase();
	unsigned char * volatile pinDst = (unsigned char *)dst->getBase();
	unsigned char * volatile pinProps = (unsigned char *)props->getBase();
	const unsigned char *s = (const unsigned char *)pinSrc + srcPos;
	unsigned char *d = (unsigned char *)pinDst + dstPos;
	unsigned char *pr = (unsigned char *)pinProps;
	size_t outLen = (size_t)dstRoom;
	hx::EnterGCFreeZone();
	int r = noteforge_lzma_encode(s, (size_t)srcLen, d, &outLen, pr, level, (unsigned int)dict, lc, lp, pb);
	hx::ExitGCFreeZone();
	if(r != 0) return -1;
	return (int)outLen;
}

static bool natLzmaDecode(Array<unsigned char> src, int srcPos, int srcLen, Array<unsigned char> dst, int dstPos, int dstLen, Array<unsigned char> props, int propsPos)
{
	unsigned char * volatile pinSrc = (unsigned char *)src->getBase();
	unsigned char * volatile pinDst = (unsigned char *)dst->getBase();
	unsigned char * volatile pinProps = (unsigned char *)props->getBase();
	const unsigned char *s = (const unsigned char *)pinSrc + srcPos;
	unsigned char *d = (unsigned char *)pinDst + dstPos;
	const unsigned char *pr = (const unsigned char *)pinProps + propsPos;
	hx::EnterGCFreeZone();
	int r = noteforge_lzma_decode(d, (size_t)dstLen, s, (size_t)srcLen, pr);
	hx::ExitGCFreeZone();
	return r == 0;
}

static bool natZstdDecode(Array<unsigned char> src, int srcPos, int srcLen, Array<unsigned char> dst, int dstPos, int dstLen)
{
	static thread_local ZSTD_DCtx *ctx = 0;
	if (!ctx) ctx = ZSTD_createDCtx();
	if (!ctx) return false;
	unsigned char * volatile pinSrc = (unsigned char *)src->getBase();
	unsigned char * volatile pinDst = (unsigned char *)dst->getBase();
	const unsigned char *s = (const unsigned char *)pinSrc + srcPos;
	unsigned char *d = (unsigned char *)pinDst + dstPos;
	hx::EnterGCFreeZone();
	size_t r = ZSTD_decompressDCtx(ctx, d, (size_t)dstLen, s, (size_t)srcLen);
	hx::ExitGCFreeZone();
	return !ZSTD_isError(r) && r == (size_t)dstLen;
}

static bool natZstdDecompressFile(::String srcPath, ::String dstPath)
{
	FILE *in = 0, *out = 0;
#ifdef _WIN32
	hx::strbuf srcBuf, dstBuf;
	in = _wfopen(srcPath.wchar_str(&srcBuf), L"rb");
	if (!in) return false;
	out = _wfopen(dstPath.wchar_str(&dstBuf), L"wb");
#else
	hx::strbuf srcBuf, dstBuf;
	in = fopen(srcPath.utf8_str(&srcBuf), "rb");
	if (!in) return false;
	out = fopen(dstPath.utf8_str(&dstBuf), "wb");
#endif
	if (!out) { fclose(in); return false; }
	ZSTD_DStream *stream = ZSTD_createDStream();
	if (!stream) { fclose(in); fclose(out); return false; }
	size_t init = ZSTD_initDStream(stream);
	bool ok = !ZSTD_isError(init);
	char inputBuffer[1 << 16];
	char outputBuffer[1 << 16];
	size_t remaining = 1;
	hx::EnterGCFreeZone();
	while (ok)
	{
		size_t got = fread(inputBuffer, 1, sizeof(inputBuffer), in);
		if (got == 0) break;
		ZSTD_inBuffer input = { inputBuffer, got, 0 };
		bool drain = false;
		while (input.pos < input.size || drain)
		{
			ZSTD_outBuffer output = { outputBuffer, sizeof(outputBuffer), 0 };
			size_t before = input.pos;
			remaining = ZSTD_decompressStream(stream, &output, &input);
			if (ZSTD_isError(remaining)) { ok = false; break; }
			if (output.pos > 0 && fwrite(outputBuffer, 1, output.pos, out) != output.pos) { ok = false; break; }
			drain = output.pos == sizeof(outputBuffer) && remaining != 0;
			if (input.pos == before && output.pos == 0) break;
		}
	}
	hx::ExitGCFreeZone();
	if (ferror(in) || remaining != 0 || fflush(out) != 0) ok = false;
	ZSTD_freeDStream(stream);
	fclose(in);
	fclose(out);
	return ok;
}

static int natZstdEncode(Array<unsigned char> src, int srcPos, int srcLen, Array<unsigned char> dst, int dstPos, int dstRoom, int level)
{
	ZSTD_CCtx *ctx = ZSTD_createCCtx();
	if (!ctx) return -1;
	ZSTD_CCtx_setParameter(ctx, ZSTD_c_compressionLevel, level);
	ZSTD_CCtx_setParameter(ctx, ZSTD_c_checksumFlag, 0);
	ZSTD_CCtx_setParameter(ctx, ZSTD_c_contentSizeFlag, 1);
	unsigned char * volatile pinSrc = (unsigned char *)src->getBase();
	unsigned char * volatile pinDst = (unsigned char *)dst->getBase();
	const unsigned char *s = (const unsigned char *)pinSrc + srcPos;
	unsigned char *d = (unsigned char *)pinDst + dstPos;
	hx::EnterGCFreeZone();
	size_t r = ZSTD_compress2(ctx, d, (size_t)dstRoom, s, (size_t)srcLen);
	hx::ExitGCFreeZone();
	ZSTD_freeCCtx(ctx);
	if(ZSTD_isError(r)) return -1;
	return (int)r;
}
')
#end
class NoteForgeNativeBridge
{
	inline public static var READ:Int = 0;
	inline public static var WRITE = 1;
	inline public static var UPDATE:Int = 2;

	public static function open(path:String, mode:Int):Int
	{
		#if cpp
		return untyped __cpp__('natFileOpen({0}, {1})', path, mode);
		#else
		throw 'cpp only sorry';
		#end
	}

	public static function close(id:Int):Void
	{
		#if cpp
		untyped __cpp__('natFileClose({0})', id);
		#end
	}

	public static function read(id:Int, bytes:Bytes, pos:Int, len:Int):Int
	{
		if (len <= 0) return 0;
		if(pos < 0 || pos + len > bytes.length) throw 'read out of range';
		#if cpp
		return untyped __cpp__('natFileRead({0}, {1}, {2}, {3})', id, bytes.getData(), pos, len);
		#else
		return 0;
		#end
	}

	public static function readFully(id:Int, bytes:Bytes, pos:Int, len:Int):Void
	{
		var got:Int = 0;
		while(got < len) {
			var n:Int = read(id, bytes, pos + got, len - got);
			if (n <= 0) throw 'file ended early??';
			got += n;
		}
	}

	public static function write(id:Int, bytes:Bytes, pos:Int, len:Int):Void
	{
		if(len <= 0) return;
		if(pos < 0 || pos + len > bytes.length) throw 'write out of range';
		#if cpp
		var put:Int = untyped __cpp__('natFileWrite({0}, {1}, {2}, {3})', id, bytes.getData(), pos, len);
		if(put != len) throw 'write failed, disk full?';
		#end
	}

	public static function seek(id:Int, offset:Float):Void
	{
		#if cpp
		var ok:Bool = untyped __cpp__('natFileSeek({0}, {1}, 0)', id, offset);
		if(!ok) throw 'seek failed';
		#end
	}

	public static function seekEnd(id:Int):Float
	{
		#if cpp
		var ok:Bool = untyped __cpp__('natFileSeek({0}, 0, 2)', id);
		if(!ok) throw 'seek failed';
		#end
		return tell(id);
	}

	public static function tell(id:Int):Float
	{
		#if cpp
		return untyped __cpp__('natFileTell({0})', id);
		#else
		return -1;
		#end
	}

	public static function flush(id:Int):Void
	{
		#if cpp
		untyped __cpp__('natFileFlush({0})', id);
		#end
	}

	public static function readAt(id:Int, offset:Float, bytes:Bytes, pos:Int, len:Int):Void
	{
		if(len <= 0) return;
		seek(id, offset);
		readFully(id, bytes, pos, len);
	}

	public static function lzmaEncode(src:Bytes, srcPos:Int, srcLen:Int, dst:Bytes, dstPos:Int, props:Bytes, level:Int, dict:Int, lc:Int = -1, lp:Int = -1,
			pb:Int = -1):Int
	{
		#if cpp
		return untyped __cpp__('natLzmaEncode({0}, {1}, {2}, {3}, {4}, {5}, {6}, {7}, {8}, {9}, {10}, {11})', src.getData(), srcPos, srcLen, dst.getData(), dstPos,
			dst.length - dstPos, props.getData(), level, dict, lc, lp, pb);
		#else
		return -1;
		#end
	}

	public static function lzmaDecode(src:Bytes, srcPos:Int, srcLen:Int, dst:Bytes, dstPos:Int, dstLen:Int, props:Bytes, propsPos:Int):Bool
	{
		#if cpp
		return untyped __cpp__('natLzmaDecode({0}, {1}, {2}, {3}, {4}, {5}, {6}, {7})', src.getData(), srcPos, srcLen, dst.getData(), dstPos, dstLen,
			props.getData(), propsPos);
		#else
		return false;
		#end
	}

	public static function zstdDecompressFile(srcPath:String, dstPath:String):Bool
	{
		#if cpp
		return untyped __cpp__('natZstdDecompressFile({0}, {1})', srcPath, dstPath);
		#else
		return false;
		#end
	}

	public static function zstdDecode(src:Bytes, srcPos:Int, srcLen:Int, dst:Bytes, dstPos:Int, dstLen:Int):Bool
	{
		if(srcPos < 0 || srcPos + srcLen > src.length || dstPos < 0 || dstPos + dstLen > dst.length) return false;
		#if cpp
		return untyped __cpp__('natZstdDecode({0}, {1}, {2}, {3}, {4}, {5})', src.getData(), srcPos, srcLen, dst.getData(), dstPos, dstLen);
		#else
		return false;
		#end
	}

	// packed size, -1 if it shit itself
	public static function zstdEncode(src:Bytes, srcPos:Int, srcLen:Int, dst:Bytes, dstPos:Int, level:Int):Int
	{
		if(srcPos < 0 || srcPos + srcLen > src.length || dstPos < 0 || dstPos > dst.length) return -1;
		#if cpp
		return untyped __cpp__('natZstdEncode({0}, {1}, {2}, {3}, {4}, {5}, {6})', src.getData(), srcPos, srcLen, dst.getData(), dstPos, dst.length - dstPos, level);
		#else
		return -1;
		#end
	}

	public static function fileSize(path:String):Float
	{
		var f:Int = open(path, READ);
		if (f < 0) return -1;
		var n:Float = seekEnd(f);
		close(f);
		return n;
	}
}

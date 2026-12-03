/* ffitest.c -- a C library for tests/ffi.test (ffi-5.x), compiled there with
 * the platform's C compiler: bit fields, unions, arrays of structs, structs
 * by value, callbacks, as that compiler lays them out */
#include <string.h>
#if defined(_WIN32)
#define EX __declspec(dllexport)
#else
#define EX
#endif

struct bits { unsigned a:3; int b:5; unsigned char c:2; unsigned long long d:40; short e; };
struct bits2 { char x; unsigned long long d:40; };
struct bits3 { unsigned char a:3; unsigned int b:20; unsigned char c:7; int :0; short s:4; };
union num { int i; double d; char s[12]; };
union ubits { unsigned int all; unsigned char lo:4; };
struct pt { double x, y; };
struct tri { struct pt v[3]; int tag; };
struct small { int a; char b; };
struct mixed { int n; float f; double d; };
struct big { double a[3]; int n; };

EX int bits_sizeof(int k) { return k == 1 ? (int)sizeof(struct bits) : k == 2 ? (int)sizeof(struct bits2) : (int)sizeof(struct bits3); }
EX void bits_fill(struct bits *p) { p->a = 5; p->b = -7; p->c = 3; p->d = 0x123456789AULL; p->e = -2; }
EX long long bits_sum(struct bits *p) { return p->a * 1000000000LL + p->b * 1000000LL + p->c * 10000LL + (long long)(p->d & 0xFFFF) + p->e; }
EX void bits2_fill(struct bits2 *p) { p->x = 'q'; p->d = 0xFEDCBA9876ULL; }
EX void bits3_fill(struct bits3 *p) { p->a = 6; p->b = 0xABCDE; p->c = 100; p->s = -3; }
EX long long bits3_sum(struct bits3 *p) { return p->a + p->b + p->c + p->s; }
EX double num_d(union num *u) { return u->d; }
EX void num_set(union num *u) { strcpy(u->s, "hi union"); }
EX int ubits_lo(union ubits *u) { return u->lo; }
EX double pts_sum(struct pt *a, int n) { double s = 0; int i; for (i = 0; i < n; i++) s += a[i].x * 10 + a[i].y; return s; }
EX void pts_fill(struct pt *a, int n) { int i; for (i = 0; i < n; i++) { a[i].x = i; a[i].y = -i; } }
EX double tri_sum(struct tri *t) { return t->v[0].x + t->v[1].y + t->v[2].x + t->tag; }
EX double pt_len2(struct pt p) { return p.x * p.x + p.y * p.y; }
EX int small_v(struct small s) { return s.a * 100 + s.b; }
EX double mixed_v(struct mixed m, int k) { return m.n + m.f + m.d + k; }
EX double big_v(int k, struct big b, double z) { return b.a[0] + b.a[1] * 10 + b.a[2] * 100 + b.n * k + z; }
EX struct big big_make(int n) { struct big b; b.a[0] = n; b.a[1] = n + 1; b.a[2] = n + 2; b.n = -n; return b; }
typedef long long (*binop)(long long, long long);
EX long long fold(binop f, int n) { long long acc = 0; int i; for (i = 1; i <= n; i++) acc = f(acc, i); return acc; }
typedef double (*dfn)(double, int);
EX double dfold(dfn f, int n) { double acc = 0; int i; for (i = 1; i <= n; i++) acc = f(acc, i); return acc; }

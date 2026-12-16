#include <stdbool.h>
typedef bool __attribute__((swiftcall)) (*ReadFlag)(void * __attribute__((swift_context)));
typedef void __attribute__((swiftcall)) (*WriteFlag)(bool,void * __attribute__((swift_context)));
static inline bool getFlag(void *getter, void *instance) { return ((ReadFlag)getter)(instance); }
static inline void setFlag(void *setter, bool value, void *instance) { ((WriteFlag)setter)(value,instance); }

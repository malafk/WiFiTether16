#ifndef WIFITETHER16_XPCMINIMAL_H
#define WIFITETHER16_XPCMINIMAL_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

typedef void *xpc_object_t;
typedef const struct _xpc_type_s *xpc_type_t;

extern const struct _xpc_type_s _xpc_type_array;
extern const struct _xpc_type_s _xpc_type_dictionary;
extern const struct _xpc_type_s _xpc_type_uint64;

#define XPC_TYPE_ARRAY (&_xpc_type_array)
#define XPC_TYPE_DICTIONARY (&_xpc_type_dictionary)
#define XPC_TYPE_UINT64 (&_xpc_type_uint64)

extern xpc_type_t xpc_get_type(xpc_object_t object);
extern xpc_object_t xpc_copy(xpc_object_t object);
extern xpc_object_t xpc_retain(xpc_object_t object);
extern void xpc_release(xpc_object_t object);

extern xpc_object_t xpc_dictionary_create(const char *const *keys,
                                          const xpc_object_t *values,
                                          size_t count);
extern void xpc_dictionary_set_uint64(xpc_object_t dictionary, const char *key,
                                      uint64_t value);
extern void xpc_dictionary_set_string(xpc_object_t dictionary, const char *key,
                                      const char *value);
extern void xpc_dictionary_set_value(xpc_object_t dictionary, const char *key,
                                     xpc_object_t value);
extern uint64_t xpc_dictionary_get_uint64(xpc_object_t dictionary,
                                          const char *key);
extern const char *xpc_dictionary_get_string(xpc_object_t dictionary,
                                             const char *key);
extern xpc_object_t xpc_dictionary_get_value(xpc_object_t dictionary,
                                             const char *key);
extern bool xpc_dictionary_apply(xpc_object_t dictionary,
                                 bool (^applier)(const char *key, xpc_object_t value));

extern size_t xpc_array_get_count(xpc_object_t array);
extern bool xpc_array_apply(xpc_object_t array,
                            bool (^applier)(size_t index, xpc_object_t value));

#endif

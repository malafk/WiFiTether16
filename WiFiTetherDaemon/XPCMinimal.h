#ifndef WIFITETHER16_XPCMINIMAL_H
#define WIFITETHER16_XPCMINIMAL_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

typedef void *xpc_object_t;
typedef void *xpc_connection_t;
typedef const struct _xpc_type_s *xpc_type_t;

extern const struct _xpc_type_s _xpc_type_array;
extern const struct _xpc_type_s _xpc_type_dictionary;
extern const struct _xpc_type_s _xpc_type_uint64;
extern const struct _xpc_type_s _xpc_type_int64;
extern const struct _xpc_type_s _xpc_type_connection;

#define XPC_TYPE_ARRAY (&_xpc_type_array)
#define XPC_TYPE_DICTIONARY (&_xpc_type_dictionary)
#define XPC_TYPE_UINT64 (&_xpc_type_uint64)
#define XPC_TYPE_INT64 (&_xpc_type_int64)
#define XPC_TYPE_CONNECTION (&_xpc_type_connection)

extern xpc_type_t xpc_get_type(xpc_object_t object);
extern char *xpc_copy_description(xpc_object_t object);
extern int64_t xpc_dictionary_get_int64(xpc_object_t dictionary, const char *key);
extern xpc_connection_t xpc_connection_create(const char *, dispatch_queue_t);
extern xpc_connection_t xpc_connection_create_mach_service(const char *, dispatch_queue_t, uint64_t);
extern void xpc_connection_set_event_handler(xpc_connection_t, void (^)(xpc_object_t));
extern void xpc_connection_resume(xpc_connection_t);
extern void xpc_connection_cancel(xpc_connection_t);
extern void xpc_connection_send_message_with_reply(xpc_connection_t, xpc_object_t,
                                                  dispatch_queue_t, void (^)(xpc_object_t));
extern void xpc_dictionary_set_connection(xpc_object_t, const char *, xpc_connection_t);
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

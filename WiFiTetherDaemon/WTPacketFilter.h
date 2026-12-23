#pragma once
#import <Foundation/Foundation.h>
#import "XPCMinimal.h"

typedef void *PFUserRef;
typedef void *PFRulesRef;

#define WT_OPTIONAL __attribute__((weak_import))

extern const char *kPFInternetSharing WT_OPTIONAL;
extern const char *kPFBase_v4 WT_OPTIONAL;
extern const char *kPFAction WT_OPTIONAL;
extern const char *kPFInterface WT_OPTIONAL;
extern const char *kPFRTableID WT_OPTIONAL;
extern const char *kPFNATRDRAddress WT_OPTIONAL;
extern const char *kPFSubDynInterface WT_OPTIONAL;

extern PFUserRef PFUserCreate(const char *userName, const char *ruleSetName,
                              dispatch_queue_t queue, void *callback) WT_OPTIONAL;
extern xpc_object_t PFUserCopyRules_S(PFUserRef user) WT_OPTIONAL;
extern PFRulesRef PFUserBeginRules(PFUserRef user) WT_OPTIONAL;
extern bool PFUserAddRule(PFUserRef user, PFRulesRef rules, xpc_object_t rule) WT_OPTIONAL;
extern void PFUserCommitRules(PFUserRef user, PFRulesRef rules,
                              void *callback, void *context) WT_OPTIONAL;
extern void PFUserClearRules(PFUserRef user, PFRulesRef rules) WT_OPTIONAL;
extern void PFUserRelease(PFUserRef user, void *context) WT_OPTIONAL;


extern void PFUserDeleteRules(PFUserRef user, void *callback, void *context) WT_OPTIONAL;

#ifndef APFNotificationFormat_h
#define APFNotificationFormat_h

#import <Foundation/Foundation.h>

// Pure presentation formatter, shared by all three modes and native fixture tests.
// No request, reservation, eligibility, network or response-state mutation.
static inline BOOL APFNFNumber(id value) { return [value isKindOfClass:NSNumber.class]; }
static inline NSString *APFNFMoney(id value) {
    if(!APFNFNumber(value)) return @"Chưa xác định";
    NSNumberFormatter *f=[NSNumberFormatter new];
    f.locale=[NSLocale localeWithLocaleIdentifier:@"vi_VN"];
    f.numberStyle=NSNumberFormatterDecimalStyle; f.groupingSeparator=@".";
    f.maximumFractionDigits=0; f.usesGroupingSeparator=YES;
    return [NSString stringWithFormat:@"%@đ",[f stringFromNumber:@([value longLongValue])]?:[value stringValue]];
}
static inline NSDictionary *APFNFDictionary(id value) {
    return [value isKindOfClass:NSDictionary.class]?value:@{};
}
static inline NSArray *APFNFArray(id value) {
    return [value isKindOfClass:NSArray.class]?value:@[];
}
// Server group proof comes from the original parent, never from Batch count.
static inline BOOL APFNFHasServerGroup(NSArray *rows,NSString *mode) {
    if(![mode isEqual:@"SERVER"]&&![mode isEqual:@"CLUSTER"])return NO;
    for(id raw in rows){
        NSDictionary *row=APFNFDictionary(raw);
        NSDictionary *member=[row[@"memberDetails"] isKindOfClass:NSDictionary.class]?row[@"memberDetails"]:row;
        id code=member[@"sourcePreGroupCode"];
        if([code isKindOfClass:NSString.class]&&[code stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].length&&[member[@"sourceOriginalSize"] integerValue]>1)return YES;
    }
    return NO;
}
static inline NSString *APFNFCleanReason(NSString *reason) {
    if(![reason isKindOfClass:NSString.class])return @"";
    NSString *trim=[reason stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    NSString *prefix=@"Server: ";
    BOOL server=[trim hasPrefix:prefix];
    NSString *content=server?[trim substringFromIndex:prefix.length]:trim;
    NSMutableArray *kept=[NSMutableArray array];
    for(NSString *part in [content componentsSeparatedByString:@"; "]){
        NSString *value=[part stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if(value.length&&[value caseInsensitiveCompare:@"rejected"]!=NSOrderedSame&&[value caseInsensitiveCompare:@"success"]!=NSOrderedSame)[kept addObject:value];
    }
    return kept.count?[NSString stringWithFormat:@"%@%@",server?prefix:@"",[kept componentsJoinedByString:@"; "]]:@"";
}
static inline NSString *APFNFMatchHeader(NSString *originalLine,id shipping,id cod,NSInteger count,NSString *route,NSString *direction,NSString *extra,BOOL dualFee) {
    NSMutableArray *lines=[NSMutableArray array];
    if(dualFee&&originalLine.length)[lines addObject:originalLine];
    [lines addObject:[NSString stringWithFormat:dualFee?@"💰 Tiền công riêng: %@":@"💰 Tiền công: %@",APFNFMoney(shipping)]];
    [lines addObject:[NSString stringWithFormat:@"💵 Tổng COD: %@",APFNFMoney(cod)]];
    [lines addObject:[NSString stringWithFormat:@"📦 %ld đơn%@",(long)count,route.length?[NSString stringWithFormat:@" · %@",route]:@""]];
    if(direction.length)[lines addObject:[NSString stringWithFormat:@"🧭 Hướng: %@",direction]];
    if(extra.length)[lines addObject:[NSString stringWithFormat:@"📏 Km phát sinh: %@",extra]];
    return [lines componentsJoinedByString:@"\n"];
}
typedef NS_ENUM(NSInteger, APFNFStatus) { APFNFSuccess, APFNFFailed, APFNFUnknown, APFNFPending, APFNFNotSent };
static inline APFNFStatus APFNFStatusFor(id status) {
    if([status isEqual:@"SUCCESS"]||[status isEqual:@"CONFIRMED_PICKED"])return APFNFSuccess;
    if([status isEqual:@"FAILED"]||[status isEqual:@"CONFIRMED_NOT_PICKED"])return APFNFFailed;
    if([status isEqual:@"NOT_SENT"])return APFNFNotSent;
    if([@[@"SUBMITTED",@"HANDOFF",@"QUEUED",@"PREPARING"] containsObject:status?:@""])return APFNFPending;
    return APFNFUnknown;
}
static inline id APFNFCOD(NSArray *rows,BOOL single,BOOL confirmedOnly,NSInteger expected) {
    NSInteger count=0; long long sum=0;
    for(id raw in rows){
        NSDictionary *row=APFNFDictionary(raw);
        if(confirmedOnly&&APFNFStatusFor(row[@"status"])!=APFNFSuccess)continue;
        count++;
        NSDictionary *member=APFNFDictionary(row[@"memberDetails"]);
        id value=single&&member[@"singleMatchCOD"]!=nil?member[@"singleMatchCOD"]:member[@"totalCOD"];
        if(!APFNFNumber(value))return nil;
        sum+=[value longLongValue];
    }
    return count==expected?@(sum):nil;
}
static inline NSString *APFNFCountLine(NSInteger total,NSInteger success,NSInteger failed,NSInteger unknown,NSInteger pending,NSInteger notSent) {
    NSMutableString *line=[NSMutableString stringWithFormat:@"📦 %ld đơn | ✅ %ld | ❌ %ld",(long)total,(long)success,(long)failed];
    if(unknown>0)[line appendFormat:@" | ⚠️ %ld",(long)unknown];
    if(pending>0)[line appendFormat:@" | ⏳ %ld",(long)pending];
    if(notSent>0)[line appendFormat:@" | ⏭ %ld",(long)notSent];
    return line;
}
// All financial values use the verified-ID buckets supplied by batchShippingAmounts.
// The count checks intentionally preserve ambiguity in split/code-only responses.
static inline NSDictionary *APFNotificationFormatBatch(NSDictionary *summary,NSString *mode,NSString *mechanism,NSString *reason,NSArray *responseCodes,NSString *originalLine,NSString *fallbackOrderLine) {
    NSInteger total=[summary[@"totalCount"] integerValue];
    NSInteger success=[summary[@"successCount"] integerValue]+[summary[@"confirmedPickedCount"] integerValue];
    NSInteger failed=[summary[@"failureCount"] integerValue]+[summary[@"confirmedNotPickedCount"] integerValue];
    NSInteger unknown=[summary[@"unknownCount"] integerValue],pending=[summary[@"pendingResponseCount"] integerValue],notSent=[summary[@"notSentCount"] integerValue];
    NSArray *rows=APFNFArray(summary[@"items"]);
    BOOL single=[mode isEqual:@"SINGLE"], cluster=[mode isEqual:@"CLUSTER"], history=[summary[@"source"] isEqual:@"assignment_history"];
    NSDictionary *shipping=APFNFDictionary(summary[@"shippingAmounts"]),*feeCounts=APFNFDictionary(shipping[@"counts"]),*amounts=APFNFDictionary(summary[@"notificationAmounts"]);
    BOOL dualFee=APFNFHasServerGroup(rows,mode)&&!history;
    if(!dualFee)originalLine=nil;
    if(dualFee&&!originalLine.length&&APFNFNumber(amounts[@"originalPrice"]))originalLine=[NSString stringWithFormat:@"💰 Tiền công ban đầu: %@",APFNFMoney(amounts[@"originalPrice"])];
    id originalCOD=APFNFCOD(rows,single,NO,total);
    if(!APFNFNumber(originalCOD)&&APFNFNumber(amounts[@"originalCOD"]))originalCOD=amounts[@"originalCOD"];
    id confirmedCOD=APFNFCOD(rows,single,YES,success);
    if(!APFNFNumber(confirmedCOD)&&APFNFNumber(amounts[@"confirmedCount"])&&[amounts[@"confirmedCount"] integerValue]==success&&APFNFNumber(amounts[@"confirmedCOD"]))confirmedCOD=amounts[@"confirmedCOD"];
    NSString *missingFee=history?@"Thiếu dữ liệu phí trong lịch sử":@"Thiếu dữ liệu phí";
    NSString *countLine=APFNFCountLine(total,success,failed,unknown,pending,notSent);
    NSMutableArray *lines=[NSMutableArray arrayWithObjects:countLine,[NSString stringWithFormat:@"Cách gửi: %@",mechanism?:@"BATCH"],nil];
    if([summary[@"assignmentId"] isKindOfClass:NSString.class]&&[summary[@"assignmentId"] length])[lines addObject:[NSString stringWithFormat:@"Assignment #%@",summary[@"assignmentId"]]];
    if(responseCodes.count)[lines addObject:[NSString stringWithFormat:@"Response code: %@",[responseCodes componentsJoinedByString:@", "]]];
    reason=APFNFCleanReason(reason);
    if(reason.length)[lines addObject:reason];
    if(pending>0)[lines addObject:[NSString stringWithFormat:@"⏳ Còn %ld phản hồi đang chờ",(long)pending]];
    if(originalLine.length)[lines addObject:originalLine];
    else if(history&&!APFNFNumber(shipping[@"totalShippingFee"])&&APFNFNumber(summary[@"totalPrice"])&&[summary[@"totalPrice"] longLongValue]>0)[lines addObject:[NSString stringWithFormat:@"Giá trị yêu cầu đã lưu: %@",APFNFMoney(summary[@"totalPrice"])]];
    NSString *shippingLine=[NSString stringWithFormat:@"💰 Tiền công riêng: %@",APFNFNumber(shipping[@"totalShippingFee"])?APFNFMoney(shipping[@"totalShippingFee"]):missingFee];
    if(dualFee)[lines addObject:shippingLine];
    [lines addObject:[NSString stringWithFormat:@"💵 Tổng COD: %@",history&&!APFNFNumber(originalCOD)?@"Thiếu dữ liệu COD trong lịch sử":APFNFMoney(originalCOD)]];
    NSMutableArray *groups[5];
    for(NSInteger i=0;i<5;i++)groups[i]=[NSMutableArray array];
    BOOL usedReceiver=NO;
    for(id raw in rows){
        NSDictionary *row=APFNFDictionary(raw); if(!row.count)continue;
        NSDictionary *member=APFNFDictionary(row[@"memberDetails"]);
        APFNFStatus status=APFNFStatusFor(row[@"status"]);
        NSString *oid=[row[@"orderId"] description]?:@"?";
        NSMutableString *line=[NSMutableString stringWithFormat:@"%@ · %@",oid,APFNFNumber(member[@"shippingFee"])?APFNFMoney(member[@"shippingFee"]):missingFee];
        if([row[@"status"] isEqual:@"RESULT_RECEIVED"])[line appendString:@" · Chưa đối chiếu ID"];
        if(single){
            NSString *kind=APFNFNumber(member[@"fromServerGroup"])?([member[@"fromServerGroup"] boolValue]?@"Thuộc chùm Server":@"Đơn lẻ độc lập"):@"";
            NSString *direction=APFNFDictionary(member[@"direction"])[@"directionText"];
            if(kind.length)[line appendFormat:@" · %@",kind];
            if([direction isKindOfClass:NSString.class]&&direction.length)[line appendFormat:@" · %@",direction];
            if(status==APFNFSuccess&&[member[@"singleCODSource"] isEqual:@"receiver_payment_amount"])usedReceiver=YES;
        }
        [groups[status] addObject:line];
    }
    NSArray *titles=@[@"✅ Thành công",@"❌ Thất bại",@"⚠️ Chưa xác minh",@"⏳ Đang chờ phản hồi",@"⏭ Chưa gửi"];
    for(NSInteger i=0;i<5;i++){
        if(![groups[i] count])continue;
        [lines addObject:[NSString stringWithFormat:@"%@ (%lu đơn)",titles[i],(unsigned long)[groups[i] count]]];
        [lines addObjectsFromArray:groups[i]];
    }
    if(!rows.count&&fallbackOrderLine.length)[lines addObject:fallbackOrderLine];
    NSString *failedLine=nil,*unknownLine=nil,*notSentLine=nil;
    BOOL failureExact=groups[APFNFFailed].count==(NSUInteger)failed;
    BOOL successExact=groups[APFNFSuccess].count==(NSUInteger)success;
    BOOL failureFeesExact=APFNFNumber(feeCounts[@"failed"])&&[feeCounts[@"failed"] integerValue]==failed&&APFNFNumber(shipping[@"failedShippingFee"]);
    BOOL successFeesExact=APFNFNumber(feeCounts[@"success"])&&[feeCounts[@"success"] integerValue]==success&&APFNFNumber(shipping[@"successfulShippingFee"]);
    if(failed>0)failedLine=[NSString stringWithFormat:@"❌ Đơn bị từ chối: %@",failureExact?(failureFeesExact?APFNFMoney(shipping[@"failedShippingFee"]):missingFee):@"Chưa xác minh theo ID"];
    if([feeCounts[@"unknown"] integerValue]>0||unknown>0||pending>0)unknownLine=[NSString stringWithFormat:@"⚠️ Phí chưa xác minh: %@",APFNFMoney(shipping[@"unknownShippingFee"])];
    if(notSent>0)notSentLine=[NSString stringWithFormat:@"⏭ Phí chưa gửi: %@",APFNFMoney(shipping[@"notSentShippingFee"])];
    if(failedLine)[lines addObject:failedLine];
    if(unknownLine)[lines addObject:unknownLine];
    if(notSentLine)[lines addObject:notSentLine];
    NSString *codLine=[NSString stringWithFormat:@"💵 COD thành công: %@",APFNFMoney(confirmedCOD)];
    [lines addObject:codLine];
    if(usedReceiver)[lines addObject:@"COD gồm số tiền thu người nhận của đơn đồ ăn"];
    if(cluster&&APFNFNumber(amounts[@"routeKm"]))[lines addObject:[NSString stringWithFormat:@"📏 Tuyến ban đầu: %.2f km",[amounts[@"routeKm"] doubleValue]]];
    if(cluster&&APFNFNumber(amounts[@"extraKm"]))[lines addObject:[NSString stringWithFormat:@"📏 Km phát sinh ban đầu: %.2f km",[amounts[@"extraKm"] doubleValue]]];
    NSString *direction=APFNFDictionary(summary[@"direction"])[@"directionText"];
    if([direction isKindOfClass:NSString.class]&&direction.length)[lines addObject:[NSString stringWithFormat:@"🧭 Hướng: %@",direction]];
    NSInteger reconciledPicked=[summary[@"confirmedPickedCount"] integerValue],reconciledNotPicked=[summary[@"confirmedNotPickedCount"] integerValue];
    if(reconciledPicked>0||reconciledNotPicked>0)[lines addObject:[NSString stringWithFormat:@"🧾 Đã đối soát: %ld đã nhận · %ld xác nhận chưa nhận",(long)reconciledPicked,(long)reconciledNotPicked]];
    NSString *successValue=success==0&&successExact?@"0đ":(successExact?(successFeesExact?APFNFMoney(shipping[@"successfulShippingFee"]):missingFee):@"Chưa xác minh theo ID");
    NSString *successLine=[NSString stringWithFormat:dualFee?@"💰 Tiền công riêng thành công (%ld/%ld): %@":@"💰 Tiền công thành công (%ld/%ld): %@",(long)success,(long)total,successValue];
    [lines addObject:successLine];
    NSMutableArray *preview=[NSMutableArray arrayWithObject:countLine];
    if([summary[@"assignmentId"] isKindOfClass:NSString.class]&&[summary[@"assignmentId"] length])[preview addObject:[NSString stringWithFormat:@"Assignment #%@",summary[@"assignmentId"]]];
    if(originalLine.length)[preview addObject:originalLine];
    if(dualFee)[preview addObject:shippingLine];[preview addObject:successLine];
    if(failedLine)[preview addObject:failedLine];
    if(unknownLine)[preview addObject:unknownLine];
    if(notSentLine)[preview addObject:notSentLine];
    [preview addObject:codLine];
    return @{@"detail":[lines componentsJoinedByString:@"\n"],@"preview":[preview componentsJoinedByString:@"\n"]};
}
#endif

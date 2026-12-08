#include "yj_context.hpp"
#include <fstream>
#include <vector>
#include <iostream>
#include <string>
#include <cstring>
using Bytes = std::vector<uint8_t>;
static yj_options balances() { return {YJ_BOOK_FONT_CAP,YJ_BOOK_FONT_CAP,nullptr,nullptr}; }
static int failures = 0;
static void check(bool ok,const char* label) {
    if (ok) std::cout << "PASS " << label << '\n';
    else { std::cerr << "FAIL " << label << '\n'; ++failures; }
}
static int boundary(const Bytes& seed) {
    // This test mode only accepts the small project-generated font fixture.
    if (seed.size() < 50 || seed.size() > 65536) return 2;
    size_t written = 0;
    auto options = balances();
    Bytes out(65536,0xcc);
    yj::Metrics base{};
    auto run = [&](const Bytes& b, size_t capacity, size_t work, size_t fail, yj::Metrics& m) {
        return yj::decode_test(b.data(),b.size(),out.data(),capacity,&options,&written,work,fail,m);
    };
    auto initial = run(seed,out.size(),YJ_WORK_CAP,0,base);
    check(initial == YJ_OK && written && !base.live && base.used <= YJ_WORK_CAP,"positive/control/cleanup");
    if (initial != YJ_OK) { std::cerr << "baseline status=" << initial << '\n'; return 1; }
    const size_t actual = written;
    yj::Metrics m{};
    auto reject = [&](const Bytes& b, size_t cap, size_t work, size_t fail, yj_status expected) {
        std::fill(out.begin(),out.end(),0xcc);
        auto status = run(b,cap,work,fail,m);
        bool ok = status == expected && written == 0 && !m.live && m.used <= work &&
               std::all_of(out.begin(),out.end(),[](uint8_t v){return v==0xcc;});
        if (!ok) std::cerr << "expected="<<expected<<" got="<<status<<" written="<<written<<" live="<<m.live<<" used="<<m.used<<'\n';
        return ok;
    };
    options.input_remaining = seed.size(); options.output_remaining = actual;
    check(run(seed,out.size(),YJ_WORK_CAP,0,m)==YJ_OK && written==actual,"exact remaining book balances");
    options.output_remaining--;
    check(reject(seed,out.size(),YJ_WORK_CAP,0,YJ_LIMIT),"output remaining minus one");
    options = balances(); options.input_remaining=seed.size()-1;
    check(reject(seed,out.size(),YJ_WORK_CAP,0,YJ_LIMIT) && !m.attempts,"input remaining minus one before allocation");
    options = balances(); options.input_remaining++;
    check(reject(seed,out.size(),YJ_WORK_CAP,0,YJ_INVALID),"invalid book balance");
    options = balances();
    check(run(seed,out.size(),base.used,0,m)==YJ_OK && !m.live,"exact working budget");
    check(reject(seed,out.size(),base.used-1,0,YJ_LIMIT),"working budget minus one");
    bool ok = true;
    for(size_t i=1;i<=base.attempts;++i) ok = reject(seed,out.size(),YJ_WORK_CAP,i,YJ_ALLOC_FAILED) && ok;
    check(ok,"every allocation failure: atomic output and cleanup");
    struct Cancel {size_t calls, at;};
    Cancel c{}; options.opaque=&c; options.cancelled=[](void* p)->int { auto& c=*static_cast<Cancel*>(p); return ++c.calls==c.at; };
    ok = true;
    for(size_t i=1;i<=base.polls+1;++i) { c={0,i}; ok=reject(seed,out.size(),YJ_WORK_CAP,0,YJ_CANCELLED) && ok; }
    check(ok,"every cancellation checkpoint: atomic output and cleanup");
    struct Reentry {const Bytes& b; bool busy;}; Reentry r{seed,false};
    options.opaque=&r; options.cancelled=[](void* p)->int {
        auto& r=*static_cast<Reentry*>(p); if(!r.busy) {auto o=balances(); uint8_t dest=0xcc; size_t w=1;
        r.busy=yj_woff2_decode(r.b.data(),r.b.size(),&dest,1,&o,&w)==YJ_BUSY && w==0 && dest==0xcc;} return 0;};
    check(run(seed,out.size(),YJ_WORK_CAP,0,m)==YJ_OK && r.busy,"overlapping request rejected without acquiring a second arena");
    options=balances(); auto bad=seed; bad[14]=1;
    check(reject(bad,out.size(),YJ_WORK_CAP,0,YJ_INVALID) && !m.attempts,"reserved field");
    bad=seed; std::memcpy(bad.data()+4,"ttcf",4);
    check(reject(bad,out.size(),YJ_WORK_CAP,0,YJ_UNSUPPORTED) && !m.attempts,"TTC before allocation");
    bad=seed; bad[12]=1;bad[13]=1;
    check(reject(bad,out.size(),YJ_WORK_CAP,0,YJ_LIMIT) && !m.attempts,"table count 257");
    bad=seed; bad[48]=(bad[48]&63)|128;
    check(reject(bad,out.size(),YJ_WORK_CAP,0,YJ_UNSUPPORTED) && !m.attempts,"unknown transform");
    bad=seed; bad[19]^=1;
    check(reject(bad,out.size(),YJ_WORK_CAP,0,YJ_INVALID) && !m.attempts,"inconsistent original size");
    bad=seed; bad.pop_back();
    check(reject(bad,out.size(),YJ_WORK_CAP,0,YJ_INVALID),"truncated file");
    bad=seed; bad.resize((bad.size()+3)&~size_t(3),0); const size_t priv=bad.size();
    auto put32=[&](size_t p,size_t v){for(int i=3;i>=0;--i){bad[p+i]=uint8_t(v); v>>=8;}};
    bad.resize(YJ_FONT_CAP); put32(8,bad.size());put32(40,priv);put32(44,bad.size()-priv);
    check(run(bad,out.size(),YJ_WORK_CAP,0,m)==YJ_OK && written==actual,"exact input cap; private data ignored");
    bad.push_back(0);put32(8,bad.size());put32(44,bad.size()-priv);
    check(reject(bad,out.size(),YJ_WORK_CAP,0,YJ_LIMIT) && !m.attempts,"input cap plus one");
    std::cout<<"allocations="<<base.attempts<<" cancel_positions="<<base.polls+1<<" arena_bytes="<<base.used<<'\n';
    return failures ? 1 : 0;
}
int main(int argc,char** argv) {
    if(argc!=3)return 2;
    bool test=std::string(argv[1])=="--boundary";
    std::ifstream f(test?argv[2]:argv[1],std::ios::binary|std::ios::ate);
    auto n=f.tellg(); if(n<0 || n>YJ_FONT_CAP)return 2;
    Bytes b(static_cast<size_t>(n)); f.seekg(0); if(!f.read(reinterpret_cast<char*>(b.data()),n))return 2;
    if(test)return boundary(b);
    Bytes out(YJ_FONT_CAP);size_t written;auto opts=balances();
    auto result=yj_woff2_decode(b.data(),b.size(),out.data(),out.size(),&opts,&written);
    if(result!=YJ_OK){std::cerr<<"decode status="<<result<<'\n';return 10+int(result);}
    std::ofstream dst(argv[2],std::ios::binary);return dst.write(reinterpret_cast<char*>(out.data()),written)?0:2;
}
